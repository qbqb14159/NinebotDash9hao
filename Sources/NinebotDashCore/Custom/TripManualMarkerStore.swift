// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Manual Marker Models

/// Preset categories for manual markers dropped during a live ride or added post-ride.
public enum TripManualMarkerKind: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case general = "general"
    case roadHazard = "road_hazard"
    case vehicleAnomaly = "vehicle_anomaly"
    case testStart = "test_start"
    case testEnd = "test_end"
    case scenic = "scenic"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .general: return "普通标记"
        case .roadHazard: return "路况异常"
        case .vehicleAnomaly: return "车辆异常"
        case .testStart: return "测试起点"
        case .testEnd: return "测试终点"
        case .scenic: return "风景地点"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "mappin.circle.fill"
        case .roadHazard: return "exclamationmark.triangle.fill"
        case .vehicleAnomaly: return "wrench.and.screwdriver.fill"
        case .testStart: return "flag.fill"
        case .testEnd: return "flag.checkered"
        case .scenic: return "camera.fill"
        }
    }
}

/// Explicit health state of the on-disk `manual_markers.json` file.
public enum TripManualMarkerStorageState: Equatable, Sendable {
    case healthy
    case readFailed(String)
    case corrupted(String)

    public var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }
}

/// Explicit errors surfaced by `TripManualMarkerStore` (never silently swallowed).
public enum TripManualMarkerStoreError: Error, LocalizedError, Equatable, Sendable {
    case storageReadFailed(String)
    case storageCorrupted(String)
    case persistenceFailed(String)
    case invalidInput(String)
    case debounced
    case markerNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .storageReadFailed(let detail):
            return "手动打点文件读取失败，已阻止覆盖原文件：\(detail)"
        case .storageCorrupted(let detail):
            return "手动打点文件已损坏，已阻止覆盖原文件：\(detail)"
        case .persistenceFailed(let detail):
            return "手动打点保存失败：\(detail)"
        case .invalidInput(let detail):
            return "无效的打点参数：\(detail)"
        case .debounced:
            return "操作过快，已防抖忽略"
        case .markerNotFound(let id):
            return "未找到指定打点记录（\(id.prefix(8))）"
        }
    }
}

/// A manual timestamped marker associated with a live ride session and/or archived trip.
///
/// Invariants:
/// - When GPS is unavailable or invalid, `latitude` and `longitude` are strictly `nil`
///   (never `(0, 0)` or fabricated coordinates).
/// - Telemetry snapshot fields capture only valid finite readings at the moment of marking.
public struct TripManualMarker: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public var tripId: String?
    public var rideSessionId: String?
    public var kind: TripManualMarkerKind
    public let createdAt: TimeInterval
    public let elapsedSec: TimeInterval?
    public let latitude: Double?
    public let longitude: Double?
    public let speedKmh: Double?
    public let powerWatts: Double?
    public let currentA: Double?
    public let voltageV: Double?
    public let socPercent: Int?
    public var note: String?
    public let isHistoricalManual: Bool
    public var isUnassignedFromRevert: Bool?
    public var updatedAt: TimeInterval

    public var hasValidCoordinate: Bool {
        guard let lat = latitude, let lon = longitude else { return false }
        return TripGeoMath.isValidCoordinate(latitude: lat, longitude: lon)
    }

    public init(
        id: String = UUID().uuidString,
        tripId: String? = nil,
        rideSessionId: String? = nil,
        kind: TripManualMarkerKind = .general,
        createdAt: TimeInterval,
        elapsedSec: TimeInterval? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        currentA: Double? = nil,
        voltageV: Double? = nil,
        socPercent: Int? = nil,
        note: String? = nil,
        isHistoricalManual: Bool = false,
        isUnassignedFromRevert: Bool? = nil,
        updatedAt: TimeInterval? = nil
    ) {
        self.id = id
        let cleanTripId = tripId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tripId = (cleanTripId?.isEmpty == false) ? cleanTripId : nil
        let cleanSessionId = rideSessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rideSessionId = (cleanSessionId?.isEmpty == false) ? cleanSessionId : nil
        self.kind = kind
        self.createdAt = createdAt.isFinite ? createdAt : 0.0
        self.elapsedSec = elapsedSec.flatMap { ($0.isFinite && $0 >= 0.0) ? $0 : nil }

        if let lat = latitude, let lon = longitude,
           TripGeoMath.isValidCoordinate(latitude: lat, longitude: lon) {
            self.latitude = lat
            self.longitude = lon
        } else {
            self.latitude = nil
            self.longitude = nil
        }

        self.speedKmh = speedKmh.flatMap { ($0.isFinite && $0 >= 0.0) ? $0 : nil }
        self.powerWatts = powerWatts.flatMap { $0.isFinite ? $0 : nil }
        self.currentA = currentA.flatMap { $0.isFinite ? $0 : nil }
        self.voltageV = voltageV.flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
        self.socPercent = socPercent.flatMap { (0...100).contains($0) ? $0 : nil }

        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = (trimmedNote?.isEmpty == false) ? trimmedNote : nil
        self.isHistoricalManual = isHistoricalManual
        self.isUnassignedFromRevert = isUnassignedFromRevert
        let fallbackUpdated = self.createdAt
        if let u = updatedAt, u.isFinite {
            self.updatedAt = u
        } else {
            self.updatedAt = fallbackUpdated
        }
    }
}

/// Export/import transfer bundle for manual markers (zero `RecordedTrip` V1/V2 schema mutation).
public struct TripManualMarkerExportBundle: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: TimeInterval
    public let markers: [TripManualMarker]

    public init(
        schemaVersion: Int = 1,
        exportedAt: TimeInterval = Date().timeIntervalSince1970,
        markers: [TripManualMarker]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.markers = markers
    }
}

public struct TripManualMarkerImportSummary: Codable, Equatable, Sendable {
    public let addedCount: Int
    public let updatedCount: Int
    public let skippedCount: Int

    public init(addedCount: Int, updatedCount: Int, skippedCount: Int) {
        self.addedCount = addedCount
        self.updatedCount = updatedCount
        self.skippedCount = skippedCount
    }
}

// MARK: - Persistent Store

/// Thread-safe, atomically persisted store for ride manual markers (`CustomTrips/manual_markers.json`).
///
/// Guarantees:
/// - Anti-misclick debounce (default 1.5s per ride session) for live marking.
/// - Atomic JSON persistence: memory is updated ONLY AFTER atomic disk write succeeds.
/// - Fail-closed storage protection: read failures and corrupted JSON prevent ALL subsequent overwrites.
/// - Off-main-thread async APIs on a dedicated serial `persistenceQueue`.
/// - Coordinates cleanly with `TripEditTransactionCoordinator` across merge, split, undo (including post-edit markers), and crash recovery.
public final class TripManualMarkerStore: @unchecked Sendable {
    public static let shared = TripManualMarkerStore()
    public static let defaultFilename = "manual_markers.json"
    public static let defaultDebounceIntervalSec: TimeInterval = 1.5

    private struct StorageEnvelope: Codable {
        let schemaVersion: Int
        let markers: [TripManualMarker]
    }

    public let directoryURL: URL
    public let fileURL: URL
    public let debounceIntervalSec: TimeInterval

    private static let persistenceQueueKey = DispatchSpecificKey<Void>()

    private let fileSystem: TripFileSystem
    private let nowProvider: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private let persistenceQueue = DispatchQueue(
        label: "com.ninebotdash.manual-markers.persistence",
        qos: .userInitiated
    )
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var _storageState: TripManualMarkerStorageState = .healthy
    private var markersById: [String: TripManualMarker] = [:]
    private var lastLiveMarkerAtBySession: [String: TimeInterval] = [:]
    private var pendingSessionBindings: [String: String] = [:]
    private var _lastUnassignedRevertMarkerIds: [String] = []

    public init(
        directoryURL: URL = TripRecorderStore.shared.directoryURL,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        debounceIntervalSec: TimeInterval = TripManualMarkerStore.defaultDebounceIntervalSec,
        nowProvider: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.directoryURL = directoryURL
        self.fileURL = directoryURL.appendingPathComponent(Self.defaultFilename)
        self.fileSystem = fileSystem
        self.debounceIntervalSec = max(0.0, debounceIntervalSec.isFinite ? debounceIntervalSec : Self.defaultDebounceIntervalSec)
        self.nowProvider = nowProvider
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
        self.persistenceQueue.setSpecific(key: Self.persistenceQueueKey, value: ())
        loadFromDiskLocked()
    }

    /// Executes `block` synchronously on `persistenceQueue` while avoiding re-entrant deadlock.
    private func executeOnPersistenceQueueSync<T>(_ block: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: Self.persistenceQueueKey) != nil {
            return try block()
        }
        return try persistenceQueue.sync {
            try block()
        }
    }

    public var storageState: TripManualMarkerStorageState {
        lock.withLock { _storageState }
    }

    /// Marker IDs that could not be uniquely attributed during the most recent revert (safely detached, `tripId = nil`).
    public var lastUnassignedRevertMarkerIds: [String] {
        lock.withLock { _lastUnassignedRevertMarkerIds }
    }

    /// Pending session-to-trip bindings awaiting retry after an archive bind write failure.
    public var pendingSessionBindingsSnapshot: [String: String] {
        lock.withLock { pendingSessionBindings }
    }

    /// All markers detached from a formal trip (either via revert or without an active live rideSessionId).
    public func unassignedMarkers() -> [TripManualMarker] {
        lock.withLock {
            Self.sortedMarkers(
                markersById.values.filter {
                    $0.tripId == nil && ($0.isUnassignedFromRevert == true || $0.rideSessionId == nil)
                }
            )
        }
    }

    /// Reassigns an unassigned marker to a formal trip ID, clearing `isUnassignedFromRevert`.
    /// Guarantees atomic disk persistence succeeds BEFORE updating in-memory state.
    @discardableResult
    public func reassignMarkerResult(
        id: String,
        toTripId tripId: String
    ) -> Result<TripManualMarker, TripManualMarkerStoreError> {
        let tid = tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tid.isEmpty else {
            return .failure(.invalidInput("目标行程 ID 不能为空"))
        }
        let now = nowProvider()
        return executeOnPersistenceQueueSync {
            lock.withLock {
                if let err = healthyStorageErrorLocked() {
                    return .failure(err)
                }
                guard var marker = markersById[id] else {
                    return .failure(.markerNotFound(id))
                }
                marker.tripId = tid
                marker.isUnassignedFromRevert = nil
                marker.updatedAt = max(now, marker.updatedAt)
                var updated = markersById
                updated[id] = marker
                do {
                    try persistMapLocked(updated)
                } catch {
                    return .failure(.persistenceFailed(error.localizedDescription))
                }
                markersById = updated
                _lastUnassignedRevertMarkerIds.removeAll { $0 == id }
                return .success(marker)
            }
        }
    }

    public func reassignMarkerAsync(
        id: String,
        toTripId tripId: String,
        completion: @escaping @Sendable (Result<TripManualMarker, TripManualMarkerStoreError>) -> Void
    ) {
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            completion(self.reassignMarkerResult(id: id, toTripId: tripId))
        }
    }

    // MARK: - Result-Returning CRUD (Fail-Closed, Write-Before-Commit)

    /// Adds a live manual marker during an active ride session with anti-misclick debounce.
    /// Guarantees atomic disk persistence succeeds BEFORE updating in-memory state.
    @discardableResult
    public func addLiveMarkerResult(
        rideSessionId: String,
        kind: TripManualMarkerKind = .general,
        createdAt: TimeInterval? = nil,
        elapsedSec: TimeInterval? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        currentA: Double? = nil,
        voltageV: Double? = nil,
        socPercent: Int? = nil,
        note: String? = nil,
        bypassDebounce: Bool = false
    ) -> Result<TripManualMarker, TripManualMarkerStoreError> {
        let sid = rideSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else {
            return .failure(.invalidInput("骑行会话 ID 不能为空"))
        }
        let ts = (createdAt?.isFinite == true) ? createdAt! : nowProvider()

        return lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            if !bypassDebounce && debounceIntervalSec > 0,
               let lastTs = lastLiveMarkerAtBySession[sid],
               ts >= lastTs - 1e-6,
               (ts - lastTs) < debounceIntervalSec {
                return .failure(.debounced)
            }
            let marker = TripManualMarker(
                tripId: nil,
                rideSessionId: sid,
                kind: kind,
                createdAt: ts,
                elapsedSec: elapsedSec,
                latitude: latitude,
                longitude: longitude,
                speedKmh: speedKmh,
                powerWatts: powerWatts,
                currentA: currentA,
                voltageV: voltageV,
                socPercent: socPercent,
                note: note,
                isHistoricalManual: false,
                updatedAt: ts
            )
            var updated = markersById
            updated[marker.id] = marker
            do {
                try persistMapLocked(updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            markersById = updated
            lastLiveMarkerAtBySession[sid] = ts
            return .success(marker)
        }
    }

    /// Off-main-thread live marker creation executing JSON encoding & atomic disk I/O on `persistenceQueue`.
    public func addLiveMarkerAsync(
        rideSessionId: String,
        kind: TripManualMarkerKind = .general,
        createdAt: TimeInterval? = nil,
        elapsedSec: TimeInterval? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        currentA: Double? = nil,
        voltageV: Double? = nil,
        socPercent: Int? = nil,
        note: String? = nil,
        bypassDebounce: Bool = false,
        completion: @escaping @Sendable (Result<TripManualMarker, TripManualMarkerStoreError>) -> Void
    ) {
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            let result = self.addLiveMarkerResult(
                rideSessionId: rideSessionId,
                kind: kind,
                createdAt: createdAt,
                elapsedSec: elapsedSec,
                latitude: latitude,
                longitude: longitude,
                speedKmh: speedKmh,
                powerWatts: powerWatts,
                currentA: currentA,
                voltageV: voltageV,
                socPercent: socPercent,
                note: note,
                bypassDebounce: bypassDebounce
            )
            completion(result)
        }
    }

    /// Adds a post-ride historical manual marker directly bound to an archived `tripId`.
    /// Guarantees atomic disk persistence succeeds BEFORE updating in-memory state.
    @discardableResult
    public func addHistoricalMarkerResult(
        tripId: String,
        kind: TripManualMarkerKind = .general,
        createdAt: TimeInterval,
        elapsedSec: TimeInterval? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        currentA: Double? = nil,
        voltageV: Double? = nil,
        socPercent: Int? = nil,
        note: String? = nil
    ) -> Result<TripManualMarker, TripManualMarkerStoreError> {
        let tid = tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tid.isEmpty, createdAt.isFinite else {
            return .failure(.invalidInput("行程 ID 或时间戳无效"))
        }
        let now = nowProvider()

        return lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            let marker = TripManualMarker(
                tripId: tid,
                rideSessionId: nil,
                kind: kind,
                createdAt: createdAt,
                elapsedSec: elapsedSec,
                latitude: latitude,
                longitude: longitude,
                speedKmh: speedKmh,
                powerWatts: powerWatts,
                currentA: currentA,
                voltageV: voltageV,
                socPercent: socPercent,
                note: note,
                isHistoricalManual: true,
                updatedAt: now
            )
            var updated = markersById
            updated[marker.id] = marker
            do {
                try persistMapLocked(updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            markersById = updated
            return .success(marker)
        }
    }

    public func addHistoricalMarkerAsync(
        tripId: String,
        kind: TripManualMarkerKind = .general,
        createdAt: TimeInterval,
        elapsedSec: TimeInterval? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        currentA: Double? = nil,
        voltageV: Double? = nil,
        socPercent: Int? = nil,
        note: String? = nil,
        completion: @escaping @Sendable (Result<TripManualMarker, TripManualMarkerStoreError>) -> Void
    ) {
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            let result = self.addHistoricalMarkerResult(
                tripId: tripId,
                kind: kind,
                createdAt: createdAt,
                elapsedSec: elapsedSec,
                latitude: latitude,
                longitude: longitude,
                speedKmh: speedKmh,
                powerWatts: powerWatts,
                currentA: currentA,
                voltageV: voltageV,
                socPercent: socPercent,
                note: note
            )
            completion(result)
        }
    }

    /// Updates a marker's `kind` and/or `note`. Passing `note: .some(nil)` or empty string clears the note.
    /// Guarantees atomic disk persistence succeeds BEFORE updating in-memory state.
    @discardableResult
    public func updateMarkerResult(
        id: String,
        kind: TripManualMarkerKind? = nil,
        note: String?? = nil
    ) -> Result<TripManualMarker, TripManualMarkerStoreError> {
        let now = nowProvider()
        return lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            guard var marker = markersById[id] else {
                return .failure(.markerNotFound(id))
            }
            if let kind {
                marker.kind = kind
            }
            if let noteUpdate = note {
                let trimmed = noteUpdate?.trimmingCharacters(in: .whitespacesAndNewlines)
                marker.note = (trimmed?.isEmpty == false) ? trimmed : nil
            }
            marker.updatedAt = max(now, marker.updatedAt)
            var updated = markersById
            updated[id] = marker
            do {
                try persistMapLocked(updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            markersById = updated
            return .success(marker)
        }
    }

    public func updateMarkerAsync(
        id: String,
        kind: TripManualMarkerKind? = nil,
        note: String?? = nil,
        completion: @escaping @Sendable (Result<TripManualMarker, TripManualMarkerStoreError>) -> Void
    ) {
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            completion(self.updateMarkerResult(id: id, kind: kind, note: note))
        }
    }

    /// Deletes a marker by ID. Guarantees atomic disk persistence succeeds BEFORE removing from memory.
    @discardableResult
    public func deleteMarkerResult(id: String) -> Result<Void, TripManualMarkerStoreError> {
        lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            guard markersById[id] != nil else {
                return .failure(.markerNotFound(id))
            }
            var updated = markersById
            updated.removeValue(forKey: id)
            do {
                try persistMapLocked(updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            markersById = updated
            return .success(())
        }
    }

    public func deleteMarkerAsync(
        id: String,
        completion: @escaping @Sendable (Result<Void, TripManualMarkerStoreError>) -> Void
    ) {
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            completion(self.deleteMarkerResult(id: id))
        }
    }

    // MARK: - Convenience Wrappers (Backed by Fail-Closed Result APIs)

    @discardableResult
    public func addLiveMarker(
        rideSessionId: String,
        kind: TripManualMarkerKind = .general,
        createdAt: TimeInterval? = nil,
        elapsedSec: TimeInterval? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        currentA: Double? = nil,
        voltageV: Double? = nil,
        socPercent: Int? = nil,
        note: String? = nil,
        bypassDebounce: Bool = false
    ) -> TripManualMarker? {
        if case .success(let marker) = addLiveMarkerResult(
            rideSessionId: rideSessionId,
            kind: kind,
            createdAt: createdAt,
            elapsedSec: elapsedSec,
            latitude: latitude,
            longitude: longitude,
            speedKmh: speedKmh,
            powerWatts: powerWatts,
            currentA: currentA,
            voltageV: voltageV,
            socPercent: socPercent,
            note: note,
            bypassDebounce: bypassDebounce
        ) {
            return marker
        }
        return nil
    }

    @discardableResult
    public func addHistoricalMarker(
        tripId: String,
        kind: TripManualMarkerKind = .general,
        createdAt: TimeInterval,
        elapsedSec: TimeInterval? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        currentA: Double? = nil,
        voltageV: Double? = nil,
        socPercent: Int? = nil,
        note: String? = nil
    ) -> TripManualMarker? {
        if case .success(let marker) = addHistoricalMarkerResult(
            tripId: tripId,
            kind: kind,
            createdAt: createdAt,
            elapsedSec: elapsedSec,
            latitude: latitude,
            longitude: longitude,
            speedKmh: speedKmh,
            powerWatts: powerWatts,
            currentA: currentA,
            voltageV: voltageV,
            socPercent: socPercent,
            note: note
        ) {
            return marker
        }
        return nil
    }

    @discardableResult
    public func updateMarker(
        id: String,
        kind: TripManualMarkerKind? = nil,
        note: String?? = nil
    ) -> TripManualMarker? {
        if case .success(let marker) = updateMarkerResult(id: id, kind: kind, note: note) {
            return marker
        }
        return nil
    }

    @discardableResult
    public func deleteMarker(id: String) -> Bool {
        if case .success = deleteMarkerResult(id: id) {
            return true
        }
        return false
    }

    /// Returns all markers bound to `tripId`, sorted chronologically.
    public func markers(forTripId tripId: String) -> [TripManualMarker] {
        let tid = tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tid.isEmpty else { return [] }
        return lock.withLock {
            Self.sortedMarkers(markersById.values.filter { $0.tripId == tid })
        }
    }

    /// Returns all markers recorded during `rideSessionId`, sorted chronologically.
    public func markers(forRideSessionId rideSessionId: String) -> [TripManualMarker] {
        let sid = rideSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return [] }
        return lock.withLock {
            Self.sortedMarkers(markersById.values.filter { $0.rideSessionId == sid })
        }
    }

    /// Returns a specific marker by ID.
    public func marker(id: String) -> TripManualMarker? {
        lock.withLock { markersById[id] }
    }

    /// Returns all stored markers sorted chronologically.
    public func allMarkers() -> [TripManualMarker] {
        lock.withLock { Self.sortedMarkers(Array(markersById.values)) }
    }

    /// Binds all live markers recorded during `sessionId` to the archived formal `tripId`.
    /// Serialized on `persistenceQueue` (FIFO after any queued `addLiveMarkerAsync`) to eliminate archive races.
    /// Throws on storage failure or damaged file; never commits memory unless atomic write succeeds,
    /// and retains `pendingSessionBindings[sid] = tid` on failure for startup/manual recovery.
    @discardableResult
    public func bindRideSessionThrowing(_ sessionId: String, toTripId tripId: String) throws -> Int {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let tid = tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !tid.isEmpty else { return 0 }
        let now = nowProvider()

        return try executeOnPersistenceQueueSync {
            try lock.withLock {
                try requireHealthyStorageLocked()
                var boundCount = 0
                var updated = markersById
                for (id, var marker) in markersById where marker.rideSessionId == sid && marker.isUnassignedFromRevert != true {
                    if marker.tripId == nil || marker.tripId == sid {
                        if marker.tripId != tid {
                            marker.tripId = tid
                            marker.updatedAt = max(now, marker.updatedAt)
                            updated[id] = marker
                            boundCount += 1
                        }
                    }
                }
                if boundCount > 0 {
                    do {
                        try persistMapLocked(updated)
                        markersById = updated
                        pendingSessionBindings.removeValue(forKey: sid)
                    } catch {
                        pendingSessionBindings[sid] = tid
                        throw error
                    }
                } else {
                    pendingSessionBindings.removeValue(forKey: sid)
                }
                lastLiveMarkerAtBySession.removeValue(forKey: sid)
                return boundCount
            }
        }
    }

    @discardableResult
    public func bindRideSessionResult(
        _ sessionId: String,
        toTripId tripId: String
    ) -> Result<Int, TripManualMarkerStoreError> {
        do {
            let count = try bindRideSessionThrowing(sessionId, toTripId: tripId)
            return .success(count)
        } catch let err as TripManualMarkerStoreError {
            return .failure(err)
        } catch {
            return .failure(.persistenceFailed(error.localizedDescription))
        }
    }

    public func bindRideSessionAsync(
        _ sessionId: String,
        toTripId tripId: String,
        completion: (@Sendable (Result<Int, TripManualMarkerStoreError>) -> Void)? = nil
    ) {
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            let result = self.bindRideSessionResult(sessionId, toTripId: tripId)
            completion?(result)
        }
    }

    @discardableResult
    public func bindRideSession(_ sessionId: String, toTripId tripId: String) -> Int {
        if case .success(let count) = bindRideSessionResult(sessionId, toTripId: tripId) {
            return count
        }
        return 0
    }

    /// Converts live markers belonging to an explicitly discarded draft/session into manageable
    /// unassigned markers (`tripId = nil`, `rideSessionId = nil`, `isUnassignedFromRevert = true`)
    /// so no marker remains bound to a non-existent trip ID and users can inspect, reassign, or delete them.
    public func detachMarkersForDiscardedSessionThrowing(_ sessionId: String) throws -> Int {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return 0 }
        let now = nowProvider()
        return try executeOnPersistenceQueueSync {
            try lock.withLock {
                try requireHealthyStorageLocked()
                var updated = markersById
                var detachedCount = 0
                for (id, var marker) in markersById {
                    let belongsToDiscardedSession = (marker.rideSessionId == sid) || (marker.tripId == sid)
                    guard belongsToDiscardedSession else { continue }
                    marker.tripId = nil
                    marker.rideSessionId = nil
                    marker.isUnassignedFromRevert = true
                    marker.updatedAt = max(now, marker.updatedAt)
                    updated[id] = marker
                    detachedCount += 1
                }
                if detachedCount > 0 {
                    try persistMapLocked(updated)
                    markersById = updated
                }
                pendingSessionBindings.removeValue(forKey: sid)
                lastLiveMarkerAtBySession.removeValue(forKey: sid)
                return detachedCount
            }
        }
    }

    @discardableResult
    public func detachMarkersForDiscardedSessionResult(
        _ sessionId: String
    ) -> Result<Int, TripManualMarkerStoreError> {
        do {
            let count = try detachMarkersForDiscardedSessionThrowing(sessionId)
            return .success(count)
        } catch let err as TripManualMarkerStoreError {
            return .failure(err)
        } catch {
            return .failure(.persistenceFailed(error.localizedDescription))
        }
    }

    /// Startup / recovery auto-binding for unbound live markers whose `rideSessionId` already matches
    /// an archived formal trip (or a pending retry mapping). Strictly ignores historical markers and
    /// revert-unassigned markers (`rideSessionId == nil` or `isUnassignedFromRevert == true`).
    @discardableResult
    public func recoverUnboundLiveMarkers(archivedTripIds: Set<String>) throws -> Int {
        let now = nowProvider()
        return try executeOnPersistenceQueueSync {
            try lock.withLock {
                try requireHealthyStorageLocked()
                var boundCount = 0
                var updated = markersById
                var boundSessionIds = Set<String>()

                for (id, var marker) in markersById {
                    guard marker.tripId == nil,
                          marker.isHistoricalManual == false,
                          marker.isUnassignedFromRevert != true,
                          let sid = marker.rideSessionId,
                          !sid.isEmpty else {
                        continue
                    }
                    let targetTripId: String?
                    if let pendingTarget = pendingSessionBindings[sid] {
                        targetTripId = pendingTarget
                    } else if archivedTripIds.contains(sid) {
                        targetTripId = sid
                    } else {
                        targetTripId = nil
                    }
                    guard let tid = targetTripId else { continue }
                    marker.tripId = tid
                    marker.updatedAt = max(now, marker.updatedAt)
                    updated[id] = marker
                    boundCount += 1
                    boundSessionIds.insert(sid)
                }

                if boundCount > 0 {
                    try persistMapLocked(updated)
                    markersById = updated
                    for sid in boundSessionIds {
                        pendingSessionBindings.removeValue(forKey: sid)
                    }
                }
                return boundCount
            }
        }
    }

    @discardableResult
    public func recoverUnboundLiveMarkersResult(
        archivedTripIds: Set<String>
    ) -> Result<Int, TripManualMarkerStoreError> {
        do {
            let count = try recoverUnboundLiveMarkers(archivedTripIds: archivedTripIds)
            return .success(count)
        } catch let err as TripManualMarkerStoreError {
            return .failure(err)
        } catch {
            return .failure(.persistenceFailed(error.localizedDescription))
        }
    }

    public func recoverUnboundLiveMarkersAsync(
        archivedTripIds: Set<String>,
        completion: (@Sendable (Result<Int, TripManualMarkerStoreError>) -> Void)? = nil
    ) {
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            let result = self.recoverUnboundLiveMarkersResult(archivedTripIds: archivedTripIds)
            completion?(result)
        }
    }

    // MARK: - Transactional Merge / Split / Undo / Crash Recovery Hooks

    /// Builds fail-closed hooks for `TripEditTransactionCoordinator.manualMarkerHooks`.
    /// Mirrors `NavigationArrivalReviewStore.makeTripEditBindingHooks()` and additionally handles
    /// post-edit markers during undo via `remapForRevert` so no marker becomes an orphan pointing to a deleted trip ID.
    public func makeTripEditBindingHooks() -> TripEditReviewBindingHooks {
        TripEditReviewBindingHooks(
            snapshotBindings: { [weak self] sourceTripIds in
                guard let self else { return [:] }
                return try self.snapshotBindingsThrowing(forSourceTripIds: sourceTripIds)
            },
            rebindForMerge: { [weak self] sourceTripIds, mergedTripId in
                guard let self else { return [:] }
                return try self.rebindForMergeThrowing(sourceTripIds: sourceTripIds, mergedTripId: mergedTripId)
            },
            rebindForSplit: { [weak self] sourceTripId, firstTripId, secondTripId, splitTimestamp in
                guard let self else { return [:] }
                return try self.rebindForSplitThrowing(
                    sourceTripId: sourceTripId,
                    firstTripId: firstTripId,
                    secondTripId: secondTripId,
                    splitTimestamp: splitTimestamp
                )
            },
            restoreBindings: { [weak self] backup in
                guard let self else { return }
                try self.restoreBindingsThrowing(backup)
            },
            remapBindings: { [weak self] backup, restoredTripIdMap in
                guard let self else { return }
                try self.remapBindingsThrowing(backup, toRestoredTripIdMap: restoredTripIdMap)
            },
            remapForRevert: { [weak self] backup, resultTripIds, restoredTrips, restoredTripIdMap in
                guard let self else { return [] }
                return try self.remapBindingsForRevertThrowing(
                    originalTripIdByMarkerId: backup,
                    resultTripIds: resultTripIds,
                    restoredTrips: restoredTrips,
                    restoredTripIdMap: restoredTripIdMap
                )
            }
        )
    }

    public func snapshotBindingsThrowing(forSourceTripIds sourceTripIds: [String]) throws -> [String: String] {
        let sourceSet = Set(sourceTripIds)
        guard !sourceSet.isEmpty else { return [:] }
        return try lock.withLock {
            try requireHealthyStorageLocked()
            var snapshot: [String: String] = [:]
            for (id, marker) in markersById {
                if let tid = marker.tripId, sourceSet.contains(tid) {
                    snapshot[id] = tid
                }
            }
            return snapshot
        }
    }

    @discardableResult
    public func rebindForMergeThrowing(
        sourceTripIds: [String],
        mergedTripId: String
    ) throws -> [String: String] {
        let sourceSet = Set(sourceTripIds)
        guard !sourceSet.isEmpty else { return [:] }
        let now = nowProvider()

        return try lock.withLock {
            try requireHealthyStorageLocked()
            var originalByMarkerId: [String: String] = [:]
            var updated = markersById
            for (id, var marker) in markersById {
                if let tid = marker.tripId, sourceSet.contains(tid) {
                    originalByMarkerId[id] = tid
                    marker.tripId = mergedTripId
                    marker.updatedAt = max(now, marker.updatedAt)
                    updated[id] = marker
                }
            }
            guard !originalByMarkerId.isEmpty else { return [:] }
            try persistMapLocked(updated)
            markersById = updated
            return originalByMarkerId
        }
    }

    @discardableResult
    public func rebindForSplitThrowing(
        sourceTripId: String,
        firstTripId: String,
        secondTripId: String,
        splitTimestamp: TimeInterval
    ) throws -> [String: String] {
        let now = nowProvider()
        return try lock.withLock {
            try requireHealthyStorageLocked()
            var originalByMarkerId: [String: String] = [:]
            var updated = markersById
            for (id, var marker) in markersById where marker.tripId == sourceTripId {
                originalByMarkerId[id] = sourceTripId
                marker.tripId = (marker.createdAt < splitTimestamp) ? firstTripId : secondTripId
                marker.updatedAt = max(now, marker.updatedAt)
                updated[id] = marker
            }
            guard !originalByMarkerId.isEmpty else { return [:] }
            try persistMapLocked(updated)
            markersById = updated
            return originalByMarkerId
        }
    }

    public func restoreBindingsThrowing(_ originalTripIdByMarkerId: [String: String]) throws {
        guard !originalTripIdByMarkerId.isEmpty else { return }
        let now = nowProvider()
        try lock.withLock {
            try requireHealthyStorageLocked()
            var changed = false
            var updated = markersById
            for (markerId, originalTripId) in originalTripIdByMarkerId {
                if var marker = updated[markerId], marker.tripId != originalTripId {
                    marker.tripId = originalTripId
                    marker.updatedAt = max(now, marker.updatedAt)
                    updated[markerId] = marker
                    changed = true
                }
            }
            if changed {
                try persistMapLocked(updated)
                markersById = updated
            }
        }
    }

    public func remapBindingsThrowing(
        _ originalTripIdByMarkerId: [String: String],
        toRestoredTripIdMap restoredTripIdMap: [String: String]
    ) throws {
        guard !originalTripIdByMarkerId.isEmpty else { return }
        let now = nowProvider()
        try lock.withLock {
            try requireHealthyStorageLocked()
            var changed = false
            var updated = markersById
            for (markerId, originalTripId) in originalTripIdByMarkerId {
                let targetTripId = restoredTripIdMap[originalTripId] ?? originalTripId
                if var marker = updated[markerId], marker.tripId != targetTripId {
                    marker.tripId = targetTripId
                    marker.updatedAt = max(now, marker.updatedAt)
                    updated[markerId] = marker
                    changed = true
                }
            }
            if changed {
                try persistMapLocked(updated)
                markersById = updated
            }
        }
    }

    /// Re-binds both pre-edit markers (`originalTripIdByMarkerId`) AND post-edit markers currently
    /// bound to `resultTripIds` when undoing a merge or split.
    /// - Single restored target (split undo): all post-edit markers re-bind directly to that restored trip.
    /// - Multiple restored targets (merge undo): post-edit markers match `createdAt` against valid segment
    ///   ranges (or `[startedAt, endedAt]`) and re-bind on a unique match.
    /// - Markers falling into inter-segment gaps or ambiguous overlaps are NEVER deleted and NEVER left
    ///   pointing to deleted `resultTripIds`; their `tripId` is detached (`nil`) and their IDs are returned.
    @discardableResult
    public func remapBindingsForRevertThrowing(
        originalTripIdByMarkerId: [String: String],
        resultTripIds: [String],
        restoredTrips: [TripEditRestoredTripInfo],
        restoredTripIdMap: [String: String]
    ) throws -> [String] {
        let now = nowProvider()
        let resultIdSet = Set(resultTripIds)

        return try lock.withLock {
            try requireHealthyStorageLocked()
            var changed = false
            var updated = markersById
            var unassignedIds: [String] = []

            // 1. Restore pre-edit markers using the explicit snapshot map
            for (markerId, originalTripId) in originalTripIdByMarkerId {
                let targetTripId = restoredTripIdMap[originalTripId] ?? originalTripId
                if var marker = updated[markerId], marker.tripId != targetTripId {
                    marker.tripId = targetTripId
                    marker.updatedAt = max(now, marker.updatedAt)
                    updated[markerId] = marker
                    changed = true
                }
            }

            // 2. Re-bind any post-edit markers currently pointing at `resultTripIds`
            let epsilon: TimeInterval = 1e-3
            for (markerId, var marker) in markersById {
                guard originalTripIdByMarkerId[markerId] == nil,
                      let currentTripId = marker.tripId,
                      resultIdSet.contains(currentTripId) else {
                    continue
                }

                let resolvedTargetId: String?
                if restoredTrips.count == 1 {
                    resolvedTargetId = restoredTrips[0].newId
                } else if restoredTrips.count > 1 {
                    let ts = marker.createdAt
                    // Prefer explicit segment ranges when present
                    let segMatches = restoredTrips.filter { info in
                        guard !info.segmentRanges.isEmpty else { return false }
                        return info.segmentRanges.contains { ts >= $0.startedAt - epsilon && ts <= $0.endedAt + epsilon }
                    }
                    if segMatches.count == 1 {
                        resolvedTargetId = segMatches[0].newId
                    } else if segMatches.count > 1 {
                        resolvedTargetId = nil
                    } else {
                        let spanMatches = restoredTrips.filter { info in
                            ts >= info.startedAt - epsilon && ts <= info.endedAt + epsilon
                        }
                        resolvedTargetId = (spanMatches.count == 1) ? spanMatches[0].newId : nil
                    }
                } else {
                    resolvedTargetId = nil
                }

                if let targetId = resolvedTargetId {
                    if marker.tripId != targetId || marker.isUnassignedFromRevert == true {
                        marker.tripId = targetId
                        marker.isUnassignedFromRevert = nil
                        marker.updatedAt = max(now, marker.updatedAt)
                        updated[markerId] = marker
                        changed = true
                    }
                } else {
                    // Safely detach so no orphan points at a deleted edited trip ID;
                    // clear rideSessionId and mark isUnassignedFromRevert = true so startup
                    // recovery NEVER mis-binds this marker back to a ride session.
                    marker.tripId = nil
                    marker.rideSessionId = nil
                    marker.isUnassignedFromRevert = true
                    marker.updatedAt = max(now, marker.updatedAt)
                    updated[markerId] = marker
                    unassignedIds.append(markerId)
                    changed = true
                }
            }

            if changed {
                try persistMapLocked(updated)
                markersById = updated
            }
            _lastUnassignedRevertMarkerIds = unassignedIds.sorted()
            return _lastUnassignedRevertMarkerIds
        }
    }

    // MARK: - Export / Import Helpers

    public func exportBundleThrowing(forTripIds tripIds: Set<String>? = nil) throws -> TripManualMarkerExportBundle {
        let exported = try lock.withLock { () -> [TripManualMarker] in
            try requireHealthyStorageLocked()
            let list: [TripManualMarker]
            if let tripIds {
                list = markersById.values.filter { marker in
                    guard let tid = marker.tripId else { return false }
                    return tripIds.contains(tid)
                }
            } else {
                list = Array(markersById.values)
            }
            return Self.sortedMarkers(list)
        }
        return TripManualMarkerExportBundle(exportedAt: nowProvider(), markers: exported)
    }

    public func exportBundle(forTripIds tripIds: Set<String>? = nil) -> TripManualMarkerExportBundle {
        let exported = lock.withLock { () -> [TripManualMarker] in
            let list: [TripManualMarker]
            if let tripIds {
                list = markersById.values.filter { marker in
                    guard let tid = marker.tripId else { return false }
                    return tripIds.contains(tid)
                }
            } else {
                list = Array(markersById.values)
            }
            return Self.sortedMarkers(list)
        }
        return TripManualMarkerExportBundle(exportedAt: nowProvider(), markers: exported)
    }

    public func exportJSON(forTripIds tripIds: Set<String>? = nil) throws -> Data {
        let bundle = exportBundle(forTripIds: tripIds)
        return try encoder.encode(bundle)
    }

    @discardableResult
    public func importBundleThrowing(_ bundle: TripManualMarkerExportBundle) throws -> TripManualMarkerImportSummary {
        try lock.withLock {
            try requireHealthyStorageLocked()
            var added = 0
            var updatedCount = 0
            var skipped = 0
            var updated = markersById
            for incoming in bundle.markers {
                if let existing = updated[incoming.id] {
                    if incoming.updatedAt > existing.updatedAt + 1e-6 {
                        updated[incoming.id] = incoming
                        updatedCount += 1
                    } else {
                        skipped += 1
                    }
                } else {
                    updated[incoming.id] = incoming
                    added += 1
                }
            }
            if added > 0 || updatedCount > 0 {
                try persistMapLocked(updated)
                markersById = updated
            }
            return TripManualMarkerImportSummary(addedCount: added, updatedCount: updatedCount, skippedCount: skipped)
        }
    }

    public enum ForwardWriteOutcome: Equatable, Sendable {
        case written
        case skippedNotNewer
        case concurrentConflict
    }

    /// Deterministic throwing SHA-256 digest of all persisted fields of a `TripManualMarker`.
    public static func persistenceDigestHexThrowing(_ marker: TripManualMarker) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(marker)
            return TripRecorderStore.sha256Hex(data)
        } catch {
            throw TripManualMarkerStoreError.persistenceFailed(error.localizedDescription)
        }
    }

    public static func persistenceDigestHex(_ marker: TripManualMarker) -> String {
        (try? persistenceDigestHexThrowing(marker)) ?? ""
    }

    /// Atomically verifies that the current stored marker matches the pre-mutation snapshot state
    /// (`expectedPreviousDigest == nil` means absent; `some(h)` means present with digest `h`)
    /// under `lock`, and writes `incoming` in a single atomic disk write if still unchanged and newer.
    public func importSingleMarkerForwardIfMatchingPreviousDigestThrowing(
        _ incoming: TripManualMarker,
        expectedPreviousDigest: String?
    ) throws -> ForwardWriteOutcome {
        try lock.withLock {
            try requireHealthyStorageLocked()
            let existing = markersById[incoming.id]
            if let expectedPrev = expectedPreviousDigest {
                guard let existing else {
                    return .concurrentConflict
                }
                let actualDigest = try Self.persistenceDigestHexThrowing(existing)
                guard actualDigest == expectedPrev else {
                    return .concurrentConflict
                }
                guard incoming.updatedAt > existing.updatedAt + 1e-6 else {
                    return .skippedNotNewer
                }
            } else {
                guard existing == nil else {
                    return .concurrentConflict
                }
            }
            var updated = markersById
            updated[incoming.id] = incoming
            try persistMapLocked(updated)
            markersById = updated
            return .written
        }
    }

    /// Atomically imports a single marker under `lock` in a single atomic disk write, returning `true`
    /// ONLY if the store actually persisted a new or updated record (and `false` if skipped because an
    /// equal-or-newer marker already existed).
    public func importSingleMarkerReturningWrittenThrowing(_ incoming: TripManualMarker) throws -> Bool {
        try lock.withLock {
            try requireHealthyStorageLocked()
            var updated = markersById
            if let existing = updated[incoming.id] {
                guard incoming.updatedAt > existing.updatedAt + 1e-6 else {
                    return false
                }
            }
            updated[incoming.id] = incoming
            try persistMapLocked(updated)
            markersById = updated
            return true
        }
    }

    /// Single-step atomic CAS restore/overwrite for transactional rollback (NEVER deletes before re-importing).
    /// Replaces the marker with `original` ONLY if the current stored marker's digest equals `expectedCurrentDigest`
    /// (or already equals `original`'s digest for idempotency).
    /// Returns `true` if restored or already equal to `original`; `false` if externally modified/removed (preserved).
    @discardableResult
    public func restoreMarkerIfMatchingDigestThrowing(
        _ original: TripManualMarker,
        expectedCurrentDigest: String
    ) throws -> Bool {
        try lock.withLock {
            try requireHealthyStorageLocked()
            guard let current = markersById[original.id] else {
                // Externally removed — do not resurrect.
                return false
            }
            let currentDigest = try Self.persistenceDigestHexThrowing(current)
            let originalDigest = try Self.persistenceDigestHexThrowing(original)
            if currentDigest == originalDigest {
                return true
            }
            guard currentDigest == expectedCurrentDigest else {
                return false
            }
            var updated = markersById
            updated[original.id] = original
            try persistMapLocked(updated)
            markersById = updated
            return true
        }
    }

    /// Single-step atomic CAS delete for transactional rollback.
    /// Deletes marker `id` ONLY if it currently exists with digest equal to `expectedCurrentDigest`.
    /// Returns `true` if deleted or already absent (idempotent); `false` if externally modified (preserved).
    @discardableResult
    public func deleteMarkerIfMatchingDigestThrowing(
        id: String,
        expectedCurrentDigest: String
    ) throws -> Bool {
        try lock.withLock {
            try requireHealthyStorageLocked()
            guard let current = markersById[id] else {
                return true
            }
            let currentDigest = try Self.persistenceDigestHexThrowing(current)
            guard currentDigest == expectedCurrentDigest else {
                return false
            }
            var updated = markersById
            updated.removeValue(forKey: id)
            try persistMapLocked(updated)
            markersById = updated
            return true
        }
    }

    @discardableResult
    public func importBundle(_ bundle: TripManualMarkerExportBundle) -> TripManualMarkerImportSummary {
        (try? importBundleThrowing(bundle)) ?? TripManualMarkerImportSummary(addedCount: 0, updatedCount: 0, skippedCount: bundle.markers.count)
    }

    @discardableResult
    public func importJSON(_ data: Data) throws -> TripManualMarkerImportSummary {
        let bundle = try decoder.decode(TripManualMarkerExportBundle.self, from: data)
        return try importBundleThrowing(bundle)
    }

    // MARK: - Dual-Marker to Custom Range Helper

    /// Converts any two markers into an ordered `(startTimestamp, endTimestamp)` range suitable for
    /// `TripRangeSelectionEngine`. Returns `nil` if timestamps are invalid or identical (zero span).
    public static func rangeFromMarkers(
        _ a: TripManualMarker,
        _ b: TripManualMarker
    ) -> (startTimestamp: TimeInterval, endTimestamp: TimeInterval)? {
        guard a.createdAt.isFinite, b.createdAt.isFinite else { return nil }
        let start = min(a.createdAt, b.createdAt)
        let end = max(a.createdAt, b.createdAt)
        guard end - start > 1e-6 else { return nil }
        return (startTimestamp: start, endTimestamp: end)
    }

    // MARK: - Persistence Helpers

    private func healthyStorageErrorLocked() -> TripManualMarkerStoreError? {
        switch _storageState {
        case .healthy:
            return nil
        case .readFailed(let detail):
            return .storageReadFailed(detail)
        case .corrupted(let detail):
            return .storageCorrupted(detail)
        }
    }

    private func requireHealthyStorageLocked() throws {
        if let err = healthyStorageErrorLocked() {
            throw err
        }
    }

    private func loadFromDiskLocked() {
        let data: Data
        do {
            data = try fileSystem.readData(from: fileURL)
        } catch {
            if TripPersistenceError.isFileNotFoundError(error) {
                _storageState = .healthy
                markersById = [:]
            } else {
                _storageState = .readFailed(error.localizedDescription)
                markersById = [:]
            }
            return
        }

        if data.isEmpty {
            _storageState = .corrupted("手动打点文件为空（0 字节），疑似受损，已禁止覆盖")
            markersById = [:]
            return
        }

        if let envelope = try? decoder.decode(StorageEnvelope.self, from: data) {
            switch buildMarkerMapCheckingDuplicates(envelope.markers) {
            case .success(let map):
                _storageState = .healthy
                markersById = map
            case .failure(.storageCorrupted(let detail)):
                _storageState = .corrupted(detail)
                markersById = [:]
            case .failure(let err):
                _storageState = .corrupted(err.localizedDescription)
                markersById = [:]
            }
        } else if let plainList = try? decoder.decode([TripManualMarker].self, from: data) {
            switch buildMarkerMapCheckingDuplicates(plainList) {
            case .success(let map):
                _storageState = .healthy
                markersById = map
            case .failure(.storageCorrupted(let detail)):
                _storageState = .corrupted(detail)
                markersById = [:]
            case .failure(let err):
                _storageState = .corrupted(err.localizedDescription)
                markersById = [:]
            }
        } else {
            _storageState = .corrupted("无法解析 JSON 内容（共 \(data.count) 字节）")
            markersById = [:]
        }
    }

    private func buildMarkerMapCheckingDuplicates(
        _ markers: [TripManualMarker]
    ) -> Result<[String: TripManualMarker], TripManualMarkerStoreError> {
        var map: [String: TripManualMarker] = Dictionary(minimumCapacity: markers.count)
        for marker in markers {
            if map[marker.id] != nil {
                return .failure(.storageCorrupted("手动打点文件包含重复记录 ID：\(marker.id)"))
            }
            map[marker.id] = marker
        }
        return .success(map)
    }

    private func persistMapLocked(_ map: [String: TripManualMarker]) throws {
        try requireHealthyStorageLocked()
        try fileSystem.createDirectory(at: directoryURL, fileProtection: true)
        let envelope = StorageEnvelope(schemaVersion: 1, markers: Self.sortedMarkers(Array(map.values)))
        let data = try encoder.encode(envelope)
        try fileSystem.writeAtomic(data, to: fileURL, fileProtection: true)
    }

    private static func sortedMarkers(_ list: [TripManualMarker]) -> [TripManualMarker] {
        list.sorted {
            if abs($0.createdAt - $1.createdAt) > 1e-6 {
                return $0.createdAt < $1.createdAt
            }
            return $0.id < $1.id
        }
    }
}
