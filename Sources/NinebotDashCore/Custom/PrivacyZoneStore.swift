// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Privacy Zone Models

/// Persistent circular privacy zone stored in canonical WGS-84 coordinates.
/// Zone names and coordinates are strictly local and MUST NEVER be written into
/// public share outputs, GPX/CSV metadata, or diagnostic logs.
public struct PrivacyZone: Codable, Equatable, Sendable, Identifiable {
    public static let minRadiusMeters: Double = 50.0
    public static let maxRadiusMeters: Double = 5_000.0

    public let id: String
    public var name: String
    public var centerLatitudeWGS84: Double
    public var centerLongitudeWGS84: Double
    public var radiusMeters: Double
    public var isEnabled: Bool
    public let createdAt: TimeInterval
    public var updatedAt: TimeInterval

    public init(
        id: String = UUID().uuidString,
        name: String,
        centerLatitudeWGS84: Double,
        centerLongitudeWGS84: Double,
        radiusMeters: Double,
        isEnabled: Bool = true,
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        updatedAt: TimeInterval? = nil
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.centerLatitudeWGS84 = centerLatitudeWGS84
        self.centerLongitudeWGS84 = centerLongitudeWGS84
        self.radiusMeters = radiusMeters
        self.isEnabled = isEnabled
        self.createdAt = createdAt.isFinite ? createdAt : 0.0
        self.updatedAt = (updatedAt?.isFinite == true) ? updatedAt! : self.createdAt
    }

    public var centerWGS84: NavigationGeoPoint {
        NavigationGeoPoint(latitude: centerLatitudeWGS84, longitude: centerLongitudeWGS84)
    }

    public var displayCenterGCJ02: NavigationGeoPoint {
        GeoCoordMath.wgs84ToGcj02(centerWGS84)
    }

    public var isValid: Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            TripGeoMath.isValidCoordinate(latitude: centerLatitudeWGS84, longitude: centerLongitudeWGS84) &&
            radiusMeters.isFinite &&
            radiusMeters >= Self.minRadiusMeters &&
            radiusMeters <= Self.maxRadiusMeters
    }
}

/// Unified masking policy combining optional start/end masking and persistent custom privacy zones.
public struct PrivacyMaskingPolicy: Equatable, Sendable {
    public var maskStartEndRegion: Bool
    public var startEndRadiusMeters: Double
    public var customZones: [PrivacyZone]

    public init(
        maskStartEndRegion: Bool = true,
        startEndRadiusMeters: Double = 300.0,
        customZones: [PrivacyZone] = []
    ) {
        self.maskStartEndRegion = maskStartEndRegion
        self.startEndRadiusMeters = max(0.0, startEndRadiusMeters.isFinite ? startEndRadiusMeters : 300.0)
        self.customZones = customZones
    }

    public static let none = PrivacyMaskingPolicy(
        maskStartEndRegion: false,
        startEndRadiusMeters: 0.0,
        customZones: []
    )

    public var enabledCustomZones: [PrivacyZone] {
        customZones.filter { $0.isEnabled && $0.isValid }
    }

    public var isMaskingActive: Bool {
        (maskStartEndRegion && startEndRadiusMeters > 0.0) || !enabledCustomZones.isEmpty
    }
}

/// Result of applying `PrivacyMaskingPolicy` to a track's points.
/// Contains zero zone names or coordinates to prevent accidental metadata leaks.
public struct PrivacyMaskedTrackResult: Equatable, Sendable {
    public let segments: [[TripTrackPoint]]
    public let hiddenPointCount: Int
    public let visiblePointCount: Int
    public let isEntireRouteHidden: Bool
    public let triggeredCustomZoneCount: Int
    public let startEndMasked: Bool

    public init(
        segments: [[TripTrackPoint]],
        hiddenPointCount: Int,
        visiblePointCount: Int,
        isEntireRouteHidden: Bool,
        triggeredCustomZoneCount: Int,
        startEndMasked: Bool
    ) {
        self.segments = segments
        self.hiddenPointCount = hiddenPointCount
        self.visiblePointCount = visiblePointCount
        self.isEntireRouteHidden = isEntireRouteHidden
        self.triggeredCustomZoneCount = triggeredCustomZoneCount
        self.startEndMasked = startEndMasked
    }

    public var coordinateSegments: [[(Double, Double)]] {
        segments.map { seg in seg.map { ($0.latitude, $0.longitude) } }
    }

    public var visibleStartTimestamp: TimeInterval? {
        segments.first?.first?.timestamp
    }

    public var visibleEndTimestamp: TimeInterval? {
        segments.last?.last?.timestamp
    }
}

/// Explicit health state of the on-disk `privacy_zones.json` file.
public enum PrivacyZoneStorageState: Equatable, Sendable {
    case healthy
    case readFailed(String)
    case corrupted(String)

    public var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }
}

/// Explicit errors surfaced by `PrivacyZoneStore`.
public enum PrivacyZoneStoreError: Error, LocalizedError, Equatable, Sendable {
    case storageReadFailed(String)
    case storageCorrupted(String)
    case persistenceFailed(String)
    case invalidInput(String)
    case zoneNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .storageReadFailed:
            return "隐私区域配置读取失败，已阻止覆盖原文件"
        case .storageCorrupted:
            return "隐私区域配置已损坏，已阻止覆盖原文件"
        case .persistenceFailed(let detail):
            return "隐私区域配置保存失败：\(detail)"
        case .invalidInput(let detail):
            return "无效的隐私区域参数：\(detail)"
        case .zoneNotFound:
            return "未找到指定的隐私区域"
        }
    }
}

/// Fail-closed export errors for masked GPX / CSV exports.
public enum PrivacyMaskedExportError: Error, LocalizedError, Equatable, Sendable {
    case storageUnavailable(PrivacyZoneStorageState)
    case entireRouteHidden
    case noValidTrackPoints

    public var errorDescription: String? {
        switch self {
        case .storageUnavailable:
            return "隐私区域配置读取失败或已损坏，为防止隐私泄露已中止脱敏导出"
        case .entireRouteHidden:
            return "整段轨迹均位于隐私脱敏范围内，已隐藏全部轨迹且禁止回退为原轨迹导出"
        case .noValidTrackPoints:
            return "行程不包含有效的经纬度轨迹点"
        }
    }
}

// MARK: - Persistent Store

/// Thread-safe, fail-closed, atomically persisted store for user-defined privacy zones (`privacy_zones.json`).
public final class PrivacyZoneStore: @unchecked Sendable {
    public static let shared = PrivacyZoneStore()
    public static let defaultFilename = "privacy_zones.json"

    private struct StorageEnvelope: Codable {
        let schemaVersion: Int
        let zones: [PrivacyZone]
    }

    public let directoryURL: URL
    public let fileURL: URL

    private let fileSystem: TripFileSystem
    private let nowProvider: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var _storageState: PrivacyZoneStorageState = .healthy
    private var zonesById: [String: PrivacyZone] = [:]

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

    public var storageState: PrivacyZoneStorageState {
        lock.withLock { _storageState }
    }

    public func allZones() -> [PrivacyZone] {
        lock.withLock { Self.sortedZones(Array(zonesById.values)) }
    }

    public func enabledZones() -> [PrivacyZone] {
        lock.withLock { Self.sortedZones(zonesById.values.filter { $0.isEnabled && $0.isValid }) }
    }

    public func zone(id: String) -> PrivacyZone? {
        lock.withLock { zonesById[id] }
    }

    /// Builds a fail-closed `PrivacyMaskingPolicy`. Returns `.failure` if storage is corrupted or unreadable.
    public func makePolicy(
        maskStartEndRegion: Bool = true,
        startEndRadiusMeters: Double = 300.0
    ) -> Result<PrivacyMaskingPolicy, PrivacyZoneStoreError> {
        lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            let enabled = Self.sortedZones(zonesById.values.filter { $0.isEnabled && $0.isValid })
            return .success(
                PrivacyMaskingPolicy(
                    maskStartEndRegion: maskStartEndRegion,
                    startEndRadiusMeters: startEndRadiusMeters,
                    customZones: enabled
                )
            )
        }
    }

    @discardableResult
    public func addZone(
        id: String = UUID().uuidString,
        name: String,
        centerLatitudeWGS84: Double,
        centerLongitudeWGS84: Double,
        radiusMeters: Double,
        isEnabled: Bool = true
    ) -> Result<PrivacyZone, PrivacyZoneStoreError> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            return .failure(.invalidInput("隐私区域名称不能为空"))
        }
        guard TripGeoMath.isValidCoordinate(latitude: centerLatitudeWGS84, longitude: centerLongitudeWGS84) else {
            return .failure(.invalidInput("无效的中心坐标"))
        }
        guard radiusMeters.isFinite,
              radiusMeters >= PrivacyZone.minRadiusMeters,
              radiusMeters <= PrivacyZone.maxRadiusMeters else {
            return .failure(.invalidInput("半径必须在 50–5000 米之间"))
        }

        let now = nowProvider()
        return lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            let zone = PrivacyZone(
                id: id,
                name: trimmedName,
                centerLatitudeWGS84: centerLatitudeWGS84,
                centerLongitudeWGS84: centerLongitudeWGS84,
                radiusMeters: radiusMeters,
                isEnabled: isEnabled,
                createdAt: now,
                updatedAt: now
            )
            var updated = zonesById
            updated[zone.id] = zone
            do {
                try persistLocked(updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            zonesById = updated
            return .success(zone)
        }
    }

    @discardableResult
    public func addZoneFromGCJ02(
        id: String = UUID().uuidString,
        name: String,
        centerLatitudeGCJ02: Double,
        centerLongitudeGCJ02: Double,
        radiusMeters: Double,
        isEnabled: Bool = true
    ) -> Result<PrivacyZone, PrivacyZoneStoreError> {
        guard TripGeoMath.isValidCoordinate(latitude: centerLatitudeGCJ02, longitude: centerLongitudeGCJ02) else {
            return .failure(.invalidInput("无效的 GCJ-02 中心坐标"))
        }
        let wgs = GeoCoordMath.gcj02ToWgs84(
            NavigationGeoPoint(latitude: centerLatitudeGCJ02, longitude: centerLongitudeGCJ02)
        )
        return addZone(
            id: id,
            name: name,
            centerLatitudeWGS84: wgs.latitude,
            centerLongitudeWGS84: wgs.longitude,
            radiusMeters: radiusMeters,
            isEnabled: isEnabled
        )
    }

    @discardableResult
    public func updateZone(
        id: String,
        name: String? = nil,
        centerLatitudeWGS84: Double? = nil,
        centerLongitudeWGS84: Double? = nil,
        radiusMeters: Double? = nil,
        isEnabled: Bool? = nil
    ) -> Result<PrivacyZone, PrivacyZoneStoreError> {
        let now = nowProvider()
        return lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            guard var zone = zonesById[id] else {
                return .failure(.zoneNotFound(id))
            }
            if let newName = name {
                let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    return .failure(.invalidInput("隐私区域名称不能为空"))
                }
                zone.name = trimmed
            }
            let newLat = centerLatitudeWGS84 ?? zone.centerLatitudeWGS84
            let newLon = centerLongitudeWGS84 ?? zone.centerLongitudeWGS84
            guard TripGeoMath.isValidCoordinate(latitude: newLat, longitude: newLon) else {
                return .failure(.invalidInput("无效的中心坐标"))
            }
            zone.centerLatitudeWGS84 = newLat
            zone.centerLongitudeWGS84 = newLon

            if let newRadius = radiusMeters {
                guard newRadius.isFinite,
                      newRadius >= PrivacyZone.minRadiusMeters,
                      newRadius <= PrivacyZone.maxRadiusMeters else {
                    return .failure(.invalidInput("半径必须在 50–5000 米之间"))
                }
                zone.radiusMeters = newRadius
            }
            if let newEnabled = isEnabled {
                zone.isEnabled = newEnabled
            }
            zone.updatedAt = max(now, zone.updatedAt)

            var updated = zonesById
            updated[id] = zone
            do {
                try persistLocked(updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            zonesById = updated
            return .success(zone)
        }
    }

    @discardableResult
    public func deleteZone(id: String) -> Result<Void, PrivacyZoneStoreError> {
        lock.withLock {
            if let err = healthyStorageErrorLocked() {
                return .failure(err)
            }
            guard zonesById[id] != nil else {
                return .failure(.zoneNotFound(id))
            }
            var updated = zonesById
            updated.removeValue(forKey: id)
            do {
                try persistLocked(updated)
            } catch {
                return .failure(.persistenceFailed(error.localizedDescription))
            }
            zonesById = updated
            return .success(())
        }
    }

    // MARK: - Persistence Internals

    private func healthyStorageErrorLocked() -> PrivacyZoneStoreError? {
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
                zonesById = [:]
            } else {
                _storageState = .readFailed(error.localizedDescription)
                zonesById = [:]
            }
            return
        }

        if data.isEmpty {
            _storageState = .corrupted("隐私区域文件为空（0 字节），疑似受损，已禁止覆盖")
            zonesById = [:]
            return
        }

        guard let envelope = try? decoder.decode(StorageEnvelope.self, from: data) else {
            _storageState = .corrupted("无法解析隐私区域 JSON（共 \(data.count) 字节）")
            zonesById = [:]
            return
        }

        var map: [String: PrivacyZone] = Dictionary(minimumCapacity: envelope.zones.count)
        for z in envelope.zones {
            if map[z.id] != nil {
                _storageState = .corrupted("隐私区域文件包含重复 ID")
                zonesById = [:]
                return
            }
            guard z.isValid else {
                _storageState = .corrupted("隐私区域文件包含非法条目")
                zonesById = [:]
                return
            }
            map[z.id] = z
        }

        _storageState = .healthy
        zonesById = map
    }

    private func persistLocked(_ map: [String: PrivacyZone]) throws {
        if let err = healthyStorageErrorLocked() {
            throw err
        }
        try fileSystem.createDirectory(at: directoryURL, fileProtection: true)
        let envelope = StorageEnvelope(schemaVersion: 1, zones: Self.sortedZones(Array(map.values)))
        let data = try encoder.encode(envelope)
        try fileSystem.writeAtomic(data, to: fileURL, fileProtection: true)
    }

    private static func sortedZones(_ list: [PrivacyZone]) -> [PrivacyZone] {
        list.sorted {
            if abs($0.createdAt - $1.createdAt) > 1e-6 {
                return $0.createdAt < $1.createdAt
            }
            return $0.id < $1.id
        }
    }
}
