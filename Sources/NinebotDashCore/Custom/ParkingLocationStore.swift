// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Parking Location Models

/// Source of a persisted parking location record.
public enum ParkingLocationSource: String, Codable, Equatable, Sendable {
    case rideArchiveConfirmed = "ride_archive_confirmed"
    case powerOffConfirmed = "power_off_confirmed"
    case manualOverride = "manual_override"
}

/// Trigger context passed to `ParkingLocationCaptureEngine`.
/// Only `.rideArchived` and `.ignitionPowerOff` are considered reliable automatic parking triggers.
public enum ParkingCaptureTrigger: String, Codable, Equatable, Sendable {
    case rideArchived = "ride_archived"
    case ignitionPowerOff = "ignition_power_off"
    case temporaryDisconnect = "temporary_disconnect"
    case briefStop = "brief_stop"
    case appBackgrounded = "app_backgrounded"
}

/// Single WGS-84 GNSS sample considered when selecting the most reliable parking fix.
public struct ParkingCaptureFixSample: Codable, Equatable, Sendable {
    public let latitudeWGS84: Double
    public let longitudeWGS84: Double
    public let timestamp: TimeInterval
    public let horizontalAccuracyMeters: Double
    public let speedKmh: Double?

    public init(
        latitudeWGS84: Double,
        longitudeWGS84: Double,
        timestamp: TimeInterval,
        horizontalAccuracyMeters: Double,
        speedKmh: Double? = nil
    ) {
        self.latitudeWGS84 = latitudeWGS84
        self.longitudeWGS84 = longitudeWGS84
        self.timestamp = timestamp
        self.horizontalAccuracyMeters = horizontalAccuracyMeters
        self.speedKmh = speedKmh
    }
}

/// Structured input evaluated by `ParkingLocationCaptureEngine`.
public struct ParkingCaptureCandidate: Equatable, Sendable {
    public let vehicleKey: String
    public let trigger: ParkingCaptureTrigger
    public let parkedAt: TimeInterval
    public let tripDistanceMeters: Double?
    public let tripDurationSec: TimeInterval?
    public let samples: [ParkingCaptureFixSample]
    public let note: String?

    public init(
        vehicleKey: String = ParkingLocationStore.defaultVehicleKey,
        trigger: ParkingCaptureTrigger,
        parkedAt: TimeInterval,
        tripDistanceMeters: Double? = nil,
        tripDurationSec: TimeInterval? = nil,
        samples: [ParkingCaptureFixSample],
        note: String? = nil
    ) {
        self.vehicleKey = vehicleKey
        self.trigger = trigger
        self.parkedAt = parkedAt
        self.tripDistanceMeters = tripDistanceMeters
        self.tripDurationSec = tripDurationSec
        self.samples = samples
        self.note = note
    }

    /// Builds a capture candidate from the tail of a newly archived `RecordedTrip`.
    /// Uses ONLY real per-point `horizontalAccuracyMeters` (never invents a fake default like 15.0m).
    /// Points without valid non-negative finite accuracy are skipped; if none remain, the candidate
    /// carries zero usable samples so `ParkingLocationCaptureEngine` rejects it safely.
    public static func fromRecordedTrip(
        _ trip: RecordedTrip,
        vehicleKey: String = ParkingLocationStore.defaultVehicleKey,
        trigger: ParkingCaptureTrigger = .rideArchived,
        tailSampleLimit: Int = 20
    ) -> ParkingCaptureCandidate {
        let validTail = trip.trackPoints
            .filter { TripGeoMath.isValidCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
            .suffix(max(1, tailSampleLimit))
        let samples: [ParkingCaptureFixSample] = validTail.compactMap { pt in
            guard let acc = pt.horizontalAccuracyMeters, acc.isFinite, acc >= 0.0 else {
                return nil
            }
            return ParkingCaptureFixSample(
                latitudeWGS84: pt.latitude,
                longitudeWGS84: pt.longitude,
                timestamp: pt.timestamp,
                horizontalAccuracyMeters: acc,
                speedKmh: pt.hasValidSpeed ? pt.speedKmh : nil
            )
        }
        return ParkingCaptureCandidate(
            vehicleKey: vehicleKey,
            trigger: trigger,
            parkedAt: trip.summary.endedAt,
            tripDistanceMeters: trip.summary.distanceKm * 1000.0,
            tripDurationSec: trip.summary.durationSec,
            samples: samples,
            note: nil
        )
    }
}

/// Persisted parking location for a single vehicle (canonical WGS-84).
public struct ParkingLocationRecord: Codable, Equatable, Sendable {
    public let vehicleKey: String
    public let latitudeWGS84: Double
    public let longitudeWGS84: Double
    public let parkedAt: TimeInterval
    public let fixTimestamp: TimeInterval
    public let horizontalAccuracyMeters: Double
    public let source: ParkingLocationSource
    public let isUncertainAccuracy: Bool
    public var note: String?
    public var updatedAt: TimeInterval

    public init(
        vehicleKey: String,
        latitudeWGS84: Double,
        longitudeWGS84: Double,
        parkedAt: TimeInterval,
        fixTimestamp: TimeInterval,
        horizontalAccuracyMeters: Double,
        source: ParkingLocationSource,
        isUncertainAccuracy: Bool,
        note: String? = nil,
        updatedAt: TimeInterval? = nil
    ) {
        self.vehicleKey = ParkingLocationStore.normalizeVehicleKey(vehicleKey)
        self.latitudeWGS84 = latitudeWGS84
        self.longitudeWGS84 = longitudeWGS84
        self.parkedAt = parkedAt
        self.fixTimestamp = fixTimestamp
        self.horizontalAccuracyMeters = horizontalAccuracyMeters
        self.source = source
        self.isUncertainAccuracy = isUncertainAccuracy
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = (trimmed?.isEmpty == false) ? trimmed : nil
        self.updatedAt = updatedAt ?? parkedAt
    }

    public var coordinateWGS84: NavigationGeoPoint {
        NavigationGeoPoint(latitude: latitudeWGS84, longitude: longitudeWGS84)
    }

    /// Display coordinate in GCJ-02 for mainland China maps; unchanged WGS-84 overseas.
    public var displayCoordinateGCJ02: NavigationGeoPoint {
        GeoCoordMath.wgs84ToGcj02(coordinateWGS84)
    }

    /// Computes distance, elapsed parked duration, and initial compass bearing from `currentWGS84`.
    public func finderMetrics(
        from currentWGS84: NavigationGeoPoint,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> ParkingFinderMetrics {
        let distance = GeoCoordMath.haversineMeters(currentWGS84, coordinateWGS84)
        let bearing = GeoCoordMath.initialBearingDeg(from: currentWGS84, to: coordinateWGS84)
        let elapsed = max(0.0, now.isFinite ? (now - parkedAt) : 0.0)
        return ParkingFinderMetrics(
            distanceMeters: distance,
            parkedDurationSec: elapsed,
            bearingDegrees: bearing
        )
    }

    /// Generates an Apple Maps walking navigation URL (GCJ-02 in mainland China, WGS-84 overseas).
    public func appleMapsWalkingURL(label: String = "停车位置") -> URL? {
        let dest = displayCoordinateGCJ02
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [
            URLQueryItem(name: "daddr", value: String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), dest.latitude, dest.longitude)),
            URLQueryItem(name: "dirflg", value: "w"),
            URLQueryItem(name: "q", value: label)
        ]
        return components?.url
    }

    /// Generates an Amap (高德地图) walking navigation URL (`dev=0` indicates GCJ-02 coordinates).
    public func amapWalkingURL(
        label: String = "停车位置",
        sourceApplication: String = "NinebotDash9hao"
    ) -> URL? {
        let dest = displayCoordinateGCJ02
        var components = URLComponents(string: "iosamap://path")
        components?.queryItems = [
            URLQueryItem(name: "sourceApplication", value: sourceApplication),
            URLQueryItem(name: "dlat", value: String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), dest.latitude)),
            URLQueryItem(name: "dlon", value: String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), dest.longitude)),
            URLQueryItem(name: "dname", value: label),
            URLQueryItem(name: "dev", value: "0"),
            URLQueryItem(name: "t", value: "2")
        ]
        return components?.url
    }
}

/// Computed helper metrics for walking back to a parked vehicle.
public struct ParkingFinderMetrics: Equatable, Sendable {
    public let distanceMeters: Double
    public let parkedDurationSec: TimeInterval
    public let bearingDegrees: Double

    public init(distanceMeters: Double, parkedDurationSec: TimeInterval, bearingDegrees: Double) {
        self.distanceMeters = distanceMeters
        self.parkedDurationSec = parkedDurationSec
        self.bearingDegrees = bearingDegrees
    }
}

/// Configurable thresholds for automatic parking capture.
public struct ParkingLocationSettings: Codable, Equatable, Sendable {
    public var autoRecordEnabled: Bool
    public var maxAcceptableAccuracyMeters: Double
    public var uncertaintyThresholdMeters: Double
    public var maxFixAgeSec: TimeInterval
    public var minTripDistanceMeters: Double
    public var minTripDurationSec: TimeInterval

    public init(
        autoRecordEnabled: Bool = true,
        maxAcceptableAccuracyMeters: Double = 65.0,
        uncertaintyThresholdMeters: Double = 35.0,
        maxFixAgeSec: TimeInterval = 120.0,
        minTripDistanceMeters: Double = 50.0,
        minTripDurationSec: TimeInterval = 15.0
    ) {
        self.autoRecordEnabled = autoRecordEnabled
        self.maxAcceptableAccuracyMeters = max(5.0, maxAcceptableAccuracyMeters.isFinite ? maxAcceptableAccuracyMeters : 65.0)
        let clampedUnc = max(5.0, uncertaintyThresholdMeters.isFinite ? uncertaintyThresholdMeters : 35.0)
        self.uncertaintyThresholdMeters = min(clampedUnc, self.maxAcceptableAccuracyMeters)
        self.maxFixAgeSec = max(10.0, maxFixAgeSec.isFinite ? maxFixAgeSec : 120.0)
        self.minTripDistanceMeters = max(0.0, minTripDistanceMeters.isFinite ? minTripDistanceMeters : 50.0)
        self.minTripDurationSec = max(0.0, minTripDurationSec.isFinite ? minTripDurationSec : 15.0)
    }

    public static let `default` = ParkingLocationSettings()
}

/// Explicit rejection reasons explaining why an automatic parking candidate did not overwrite existing state.
public enum ParkingCaptureRejectionReason: Error, Equatable, Sendable {
    case autoRecordDisabled
    case unreliableTrigger(ParkingCaptureTrigger)
    case tripTooShort
    case noValidFix
    case staleFix
    case poorAccuracy
    case indoorDriftDetected
}

/// Explicit health state of the on-disk `parking_locations.json` file.
public enum ParkingLocationStorageState: Equatable, Sendable {
    case healthy
    case readFailed(String)
    case corrupted(String)

    public var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }
}

/// Explicit errors surfaced by `ParkingLocationStore`.
public enum ParkingLocationStoreError: Error, LocalizedError, Equatable, Sendable {
    case storageReadFailed(String)
    case storageCorrupted(String)
    case persistenceFailed(String)
    case invalidInput(String)
    case captureRejected(ParkingCaptureRejectionReason)

    public var errorDescription: String? {
        switch self {
        case .storageReadFailed(let detail):
            return "停车位置文件读取失败，已阻止覆盖原文件：\(detail)"
        case .storageCorrupted(let detail):
            return "停车位置文件已损坏，已阻止覆盖原文件：\(detail)"
        case .persistenceFailed(let detail):
            return "停车位置保存失败：\(detail)"
        case .invalidInput(let detail):
            return "无效的停车位置参数：\(detail)"
        case .captureRejected(let reason):
            return "未更新停车位置（\(reason)）"
        }
    }
}

// MARK: - Capture Engine

/// Pure evaluation engine for filtering unreliable triggers, stale fixes, poor accuracy, and indoor GPS drift.
public enum ParkingLocationCaptureEngine {
    public static func evaluate(
        candidate: ParkingCaptureCandidate,
        settings: ParkingLocationSettings = .default
    ) -> Result<ParkingLocationRecord, ParkingCaptureRejectionReason> {
        guard settings.autoRecordEnabled else {
            return .failure(.autoRecordDisabled)
        }

        let source: ParkingLocationSource
        switch candidate.trigger {
        case .rideArchived:
            source = .rideArchiveConfirmed
        case .ignitionPowerOff:
            source = .powerOffConfirmed
        case .temporaryDisconnect, .briefStop, .appBackgrounded:
            return .failure(.unreliableTrigger(candidate.trigger))
        }

        if candidate.trigger == .rideArchived {
            if let dist = candidate.tripDistanceMeters, dist.isFinite, dist < settings.minTripDistanceMeters {
                return .failure(.tripTooShort)
            }
            if let dur = candidate.tripDurationSec, dur.isFinite, dur < settings.minTripDurationSec {
                return .failure(.tripTooShort)
            }
        }

        guard candidate.parkedAt.isFinite else {
            return .failure(.noValidFix)
        }

        let validCoordSamples = candidate.samples.filter { s in
            TripGeoMath.isValidCoordinate(latitude: s.latitudeWGS84, longitude: s.longitudeWGS84) &&
                s.timestamp.isFinite &&
                s.horizontalAccuracyMeters.isFinite
        }
        guard !validCoordSamples.isEmpty else {
            return .failure(.noValidFix)
        }

        let freshSamples = validCoordSamples.filter { s in
            abs(candidate.parkedAt - s.timestamp) <= settings.maxFixAgeSec
        }
        guard !freshSamples.isEmpty else {
            return .failure(.staleFix)
        }

        let accurateSamples = freshSamples.filter { s in
            s.horizontalAccuracyMeters >= 0.0 &&
                s.horizontalAccuracyMeters <= settings.maxAcceptableAccuracyMeters
        }
        guard !accurateSamples.isEmpty else {
            return .failure(.poorAccuracy)
        }

        // Sort chronologically so the tail represents the closest fixes to parking time.
        let ordered = accurateSamples.sorted { $0.timestamp < $1.timestamp }

        // Detect indoor / stationary GPS drift at the tail:
        // If a near-stationary sample jumps implausibly far from its preceding sample (or degrades sharply in accuracy while jumping),
        // skip it and inspect earlier reliable samples. If every fresh sample exhibits drift, reject cleanly.
        var chosen: ParkingCaptureFixSample?
        var sawDrift = false

        var idx = ordered.count - 1
        while idx >= 0 {
            let current = ordered[idx]
            if idx > 0 {
                let prev = ordered[idx - 1]
                if isStationaryIndoorDrift(from: prev, to: current) {
                    sawDrift = true
                    idx -= 1
                    continue
                }
            } else if sawDrift && ordered.count >= 2 && (current.speedKmh ?? 0.0) <= 2.5 {
                // Every sample in the window was part of an unanchored stationary drift burst.
                return .failure(.indoorDriftDetected)
            }
            chosen = current
            break
        }

        // If the only remaining sample at index 0 was preceded by drifting tail samples, check if it's stable.
        // If even a 2-sample pair drifted and index 0 itself was stationary with terrible jump, handle cleanly:
        if let picked = chosen {
            // If all tail samples were rejected because of drift and only an older anchor remains,
            // verify the anchor itself is not significantly worse than the acceptable threshold.
            let isUncertain = picked.horizontalAccuracyMeters > settings.uncertaintyThresholdMeters
            let record = ParkingLocationRecord(
                vehicleKey: candidate.vehicleKey,
                latitudeWGS84: picked.latitudeWGS84,
                longitudeWGS84: picked.longitudeWGS84,
                parkedAt: candidate.parkedAt,
                fixTimestamp: picked.timestamp,
                horizontalAccuracyMeters: picked.horizontalAccuracyMeters,
                source: source,
                isUncertainAccuracy: isUncertain,
                note: candidate.note,
                updatedAt: candidate.parkedAt
            )
            return .success(record)
        }

        return .failure(sawDrift ? .indoorDriftDetected : .noValidFix)
    }

    private static func isStationaryIndoorDrift(
        from prev: ParkingCaptureFixSample,
        to current: ParkingCaptureFixSample
    ) -> Bool {
        let dt = current.timestamp - prev.timestamp
        guard dt > 0.0 && dt <= 45.0 else { return false }

        let prevSpeed = prev.speedKmh ?? 0.0
        let currSpeed = current.speedKmh ?? 0.0
        let bothNearStationary = prevSpeed <= 2.5 && currSpeed <= 2.5
        guard bothNearStationary else { return false }

        let jumpMeters = TripGeoMath.haversineMeters(
            lat1: prev.latitudeWGS84, lon1: prev.longitudeWGS84,
            lat2: current.latitudeWGS84, lon2: current.longitudeWGS84
        )
        let impliedSpeedMps = jumpMeters / max(0.5, dt)
        let accuracyDegradedSharply = prev.horizontalAccuracyMeters > 0
            && current.horizontalAccuracyMeters >= prev.horizontalAccuracyMeters * 2.2
            && jumpMeters >= 25.0

        // Stationary vehicle cannot teleport > 35m or imply > 8 m/s (~28.8 km/h) while speed is <= 2.5 km/h.
        if jumpMeters >= 35.0 && impliedSpeedMps >= 4.0 {
            return true
        }
        if jumpMeters >= 60.0 {
            return true
        }
        if accuracyDegradedSharply {
            return true
        }
        return false
    }
}

// MARK: - Persistent Store

/// Thread-safe, fail-closed, atomically persisted store for per-vehicle parking locations (`parking_locations.json`).
public final class ParkingLocationStore: @unchecked Sendable {
    public static let shared = ParkingLocationStore()
    public static let defaultFilename = "parking_locations.json"
    public static let defaultVehicleKey = "default"

    private struct StorageEnvelope: Codable {
        let schemaVersion: Int
        let settings: ParkingLocationSettings
        let records: [ParkingLocationRecord]
    }

    public let directoryURL: URL
    public let fileURL: URL

    private let fileSystem: TripFileSystem
    private let nowProvider: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var _storageState: ParkingLocationStorageState = .healthy
    private var _settings: ParkingLocationSettings = .default
    private var recordsByVehicleKey: [String: ParkingLocationRecord] = [:]

    public init(
        directoryURL: URL = TripRecorderStore.shared.directoryURL,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        nowProvider: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.directoryURL = directoryURL
        self.fileURL = directoryURL.appendingPathComponent(Self.defaultFilename)
        self.fileSystem = fileSystem
        self.nowProvider = nowProvider
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
        loadFromDiskLocked()
    }

    public static func normalizeVehicleKey(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? defaultVehicleKey : trimmed.lowercased()
    }

    public var storageState: ParkingLocationStorageState {
        lock.withLock { _storageState }
    }

    public var settings: ParkingLocationSettings {
        lock.withLock { _settings }
    }

    public func parkingLocation(forVehicleKey vehicleKey: String = defaultVehicleKey) -> ParkingLocationRecord? {
        let key = Self.normalizeVehicleKey(vehicleKey)
        return lock.withLock { recordsByVehicleKey[key] }
    }

    public func allParkingLocations() -> [ParkingLocationRecord] {
        lock.withLock {
            recordsByVehicleKey.values.sorted {
                if abs($0.parkedAt - $1.parkedAt) > 1e-6 {
                    return $0.parkedAt > $1.parkedAt
                }
                return $0.vehicleKey < $1.vehicleKey
            }
        }
    }

    @discardableResult
    public func updateSettings(
        _ newSettings: ParkingLocationSettings
    ) -> Result<ParkingLocationSettings, ParkingLocationStoreError> {
        lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            do {
                try persistLocked(settings: newSettings, records: recordsByVehicleKey)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            _settings = newSettings
            return .success(newSettings)
        }
    }

    @discardableResult
    public func recordAutoParking(
        candidate: ParkingCaptureCandidate
    ) -> Result<ParkingLocationRecord, ParkingLocationStoreError> {
        lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            switch ParkingLocationCaptureEngine.evaluate(candidate: candidate, settings: _settings) {
            case .failure(let reason):
                return .failure(.captureRejected(reason))
            case .success(let record):
                if let existing = recordsByVehicleKey[record.vehicleKey] {
                    // Reject stale/older auto-capture overwriting a newer auto or manual parking record.
                    if record.parkedAt < existing.parkedAt - 1e-6 {
                        return .failure(.captureRejected(.staleFix))
                    }
                    // Equal timestamp is idempotent: preserve existing record (manual always wins on tie).
                    if abs(record.parkedAt - existing.parkedAt) <= 1e-6 {
                        return .success(existing)
                    }
                }
                var updated = recordsByVehicleKey
                updated[record.vehicleKey] = record
                do {
                    try persistLocked(settings: _settings, records: updated)
                } catch {
                    return .failure(.persistenceFailed(error.localizedDescription))
                }
                recordsByVehicleKey = updated
                return .success(record)
            }
        }
    }

    @discardableResult
    public func setManualParkingLocation(
        vehicleKey: String = defaultVehicleKey,
        latitudeWGS84: Double,
        longitudeWGS84: Double,
        parkedAt: TimeInterval? = nil,
        horizontalAccuracyMeters: Double = 5.0,
        note: String? = nil
    ) -> Result<ParkingLocationRecord, ParkingLocationStoreError> {
        guard TripGeoMath.isValidCoordinate(latitude: latitudeWGS84, longitude: longitudeWGS84) else {
            return .failure(.invalidInput("无效的 WGS-84 坐标"))
        }
        let now = nowProvider()
        let ts = (parkedAt?.isFinite == true) ? parkedAt! : now
        let acc = (horizontalAccuracyMeters.isFinite && horizontalAccuracyMeters >= 0) ? horizontalAccuracyMeters : 5.0

        return lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            let record = ParkingLocationRecord(
                vehicleKey: vehicleKey,
                latitudeWGS84: latitudeWGS84,
                longitudeWGS84: longitudeWGS84,
                parkedAt: ts,
                fixTimestamp: ts,
                horizontalAccuracyMeters: acc,
                source: .manualOverride,
                isUncertainAccuracy: acc > _settings.uncertaintyThresholdMeters,
                note: note,
                updatedAt: now
            )
            var updated = recordsByVehicleKey
            updated[record.vehicleKey] = record
            do {
                try persistLocked(settings: _settings, records: updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            recordsByVehicleKey = updated
            return .success(record)
        }
    }

    /// Convenience helper for manual map picking on mainland China GCJ-02 map surfaces.
    /// Converts GCJ-02 -> canonical WGS-84 before persisting.
    @discardableResult
    public func setManualParkingLocationFromGCJ02(
        vehicleKey: String = defaultVehicleKey,
        latitudeGCJ02: Double,
        longitudeGCJ02: Double,
        parkedAt: TimeInterval? = nil,
        horizontalAccuracyMeters: Double = 5.0,
        note: String? = nil
    ) -> Result<ParkingLocationRecord, ParkingLocationStoreError> {
        guard TripGeoMath.isValidCoordinate(latitude: latitudeGCJ02, longitude: longitudeGCJ02) else {
            return .failure(.invalidInput("无效的 GCJ-02 坐标"))
        }
        let wgs = GeoCoordMath.gcj02ToWgs84(
            NavigationGeoPoint(latitude: latitudeGCJ02, longitude: longitudeGCJ02)
        )
        return setManualParkingLocation(
            vehicleKey: vehicleKey,
            latitudeWGS84: wgs.latitude,
            longitudeWGS84: wgs.longitude,
            parkedAt: parkedAt,
            horizontalAccuracyMeters: horizontalAccuracyMeters,
            note: note
        )
    }

    @discardableResult
    public func clearParkingLocation(
        vehicleKey: String = defaultVehicleKey
    ) -> Result<Void, ParkingLocationStoreError> {
        let key = Self.normalizeVehicleKey(vehicleKey)
        return lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            var updated = recordsByVehicleKey
            updated.removeValue(forKey: key)
            do {
                try persistLocked(settings: _settings, records: updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            recordsByVehicleKey = updated
            return .success(())
        }
    }

    // MARK: - Persistence Internals

    private func healthyStorageErrorLocked() -> ParkingLocationStoreError? {
        switch _storageState {
        case .healthy:
            return nil
        case .readFailed(let detail):
            return .storageReadFailed(detail)
        case .corrupted(let detail):
            return .storageCorrupted(detail)
        }
    }

    private func loadFromDiskLocked() {
        let data: Data
        do {
            data = try fileSystem.readData(from: fileURL)
        } catch {
            if TripPersistenceError.isFileNotFoundError(error) {
                _storageState = .healthy
                _settings = .default
                recordsByVehicleKey = [:]
            } else {
                _storageState = .readFailed(error.localizedDescription)
                recordsByVehicleKey = [:]
            }
            return
        }

        if data.isEmpty {
            _storageState = .corrupted("停车位置文件为空（0 字节），疑似受损，已禁止覆盖")
            recordsByVehicleKey = [:]
            return
        }

        guard let envelope = try? decoder.decode(StorageEnvelope.self, from: data) else {
            _storageState = .corrupted("无法解析停车位置 JSON（共 \(data.count) 字节）")
            recordsByVehicleKey = [:]
            return
        }

        var map: [String: ParkingLocationRecord] = Dictionary(minimumCapacity: envelope.records.count)
        for rec in envelope.records {
            let key = Self.normalizeVehicleKey(rec.vehicleKey)
            if map[key] != nil {
                _storageState = .corrupted("停车位置文件包含重复车辆键：\(key)")
                recordsByVehicleKey = [:]
                return
            }
            guard TripGeoMath.isValidCoordinate(latitude: rec.latitudeWGS84, longitude: rec.longitudeWGS84) else {
                _storageState = .corrupted("停车位置文件包含非法坐标（vehicleKey=\(key)）")
                recordsByVehicleKey = [:]
                return
            }
            map[key] = rec
        }

        _storageState = .healthy
        _settings = envelope.settings
        recordsByVehicleKey = map
    }

    private func persistLocked(
        settings: ParkingLocationSettings,
        records: [String: ParkingLocationRecord]
    ) throws {
        if let err = healthyStorageErrorLocked() {
            throw err
        }
        try fileSystem.createDirectory(at: directoryURL, fileProtection: true)
        let sorted = records.values.sorted { $0.vehicleKey < $1.vehicleKey }
        let envelope = StorageEnvelope(schemaVersion: 1, settings: settings, records: sorted)
        let data = try encoder.encode(envelope)
        try fileSystem.writeAtomic(data, to: fileURL, fileProtection: true)
    }
}
