// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Persistent standalone vehicle profile record independent of trip sidecars or transient device caches.
public struct VehicleProfileRecord: Codable, Equatable, Sendable {
    public let vehicleKey: String
    public var displayName: String
    public var batteryDeviceUUID: String?
    public var updatedAt: TimeInterval

    public init(
        vehicleKey: String,
        displayName: String,
        batteryDeviceUUID: String? = nil,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.vehicleKey = VehicleProfileRegistryStore.normalizeKey(vehicleKey)
        self.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBat = batteryDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.batteryDeviceUUID = (cleanBat?.isEmpty == false) ? cleanBat : nil
        self.updatedAt = updatedAt
    }
}

/// Standalone persistent registry mapping stable vehicle keys (BLE device ID / profile ID)
/// to human-readable display names and optional battery associations.
/// Stored as atomic JSON under `<directoryURL>/VehicleProfiles/profiles.json`.
public final class VehicleProfileRegistryStore: @unchecked Sendable {
    public static let shared = VehicleProfileRegistryStore()

    public static let directoryName = "VehicleProfiles"
    public static let fileName = "profiles.json"

    private let lock = NSLock()
    public let directoryURL: URL
    public let fileSystem: TripFileSystem

    public var registryFileURL: URL {
        directoryURL
            .appendingPathComponent(Self.directoryName, isDirectory: true)
            .appendingPathComponent(Self.fileName, isDirectory: false)
    }

    public init(
        directoryURL: URL? = nil,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directoryURL = docs.appendingPathComponent("CustomTrips", isDirectory: true)
        }
        self.fileSystem = fileSystem
    }

    public static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    /// Strict throwing read of all persisted vehicle profiles.
    /// Returns empty dictionary ONLY when the registry file does not exist yet.
    public func loadAllThrowing() throws -> [String: VehicleProfileRecord] {
        try lock.withLock {
            try loadAllLocked()
        }
    }

    /// Convenience non-throwing snapshot for UI display (returns empty map on missing or unreadable file).
    public func allProfiles() -> [String: VehicleProfileRecord] {
        (try? loadAllThrowing()) ?? [:]
    }

    /// Returns a normalized `[vehicleKey: displayName]` dictionary suitable for backup export and UI lookup.
    public func allDisplayNamesMap() -> [String: String] {
        var out: [String: String] = [:]
        for (key, rec) in allProfiles() {
            let name = rec.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !name.isEmpty {
                out[key] = name
            }
        }
        return out
    }

    public func profile(for vehicleKey: String) -> VehicleProfileRecord? {
        let normalized = Self.normalizeKey(vehicleKey)
        guard !normalized.isEmpty else { return nil }
        return allProfiles()[normalized]
    }

    public func displayName(for vehicleKey: String) -> String? {
        let normalized = Self.normalizeKey(vehicleKey)
        guard !normalized.isEmpty else { return nil }
        guard let rec = allProfiles()[normalized] else { return nil }
        let clean = rec.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    /// Atomically inserts or updates a vehicle profile record.
    public func upsertThrowing(_ record: VehicleProfileRecord) throws {
        let key = Self.normalizeKey(record.vehicleKey)
        let name = record.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !name.isEmpty else { return }
        try lock.withLock {
            var current = try loadAllLocked()
            current[key] = VehicleProfileRecord(
                vehicleKey: key,
                displayName: name,
                batteryDeviceUUID: record.batteryDeviceUUID,
                updatedAt: record.updatedAt
            )
            try persistLocked(current)
        }
    }

    /// Convenience non-throwing upsert for live UI/session observation.
    @discardableResult
    public func upsert(
        vehicleKey: String,
        displayName: String,
        batteryDeviceUUID: String? = nil,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        do {
            try upsertThrowing(
                VehicleProfileRecord(
                    vehicleKey: vehicleKey,
                    displayName: displayName,
                    batteryDeviceUUID: batteryDeviceUUID,
                    updatedAt: updatedAt
                )
            )
            return true
        } catch {
            return false
        }
    }

    /// Transactional replace/delete helper used by restore and rollback.
    /// Passing `nil` removes the profile entry for `vehicleKey`.
    public func replaceProfileThrowing(_ record: VehicleProfileRecord?, for vehicleKey: String) throws {
        let key = Self.normalizeKey(vehicleKey)
        guard !key.isEmpty else { return }
        try lock.withLock {
            var current = try loadAllLocked()
            if let record {
                let name = record.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                if name.isEmpty {
                    current.removeValue(forKey: key)
                } else {
                    current[key] = VehicleProfileRecord(
                        vehicleKey: key,
                        displayName: name,
                        batteryDeviceUUID: record.batteryDeviceUUID,
                        updatedAt: record.updatedAt
                    )
                }
            } else {
                current.removeValue(forKey: key)
            }
            try persistLocked(current)
        }
    }

    public func removeThrowing(vehicleKey: String) throws {
        try replaceProfileThrowing(nil, for: vehicleKey)
    }

    public enum ForwardWriteOutcome: Equatable, Sendable {
        case written
        case concurrentConflict
    }

    /// Deterministic throwing SHA-256 digest of all persisted fields of a `VehicleProfileRecord`.
    public static func persistenceDigestHexThrowing(_ record: VehicleProfileRecord) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(record)
            return TripRecorderStore.sha256Hex(data)
        } catch {
            throw TripPersistenceError.encodingFailed(underlyingMessage: "车辆档案摘要编码失败: \(error.localizedDescription)")
        }
    }

    public static func persistenceDigestHex(_ record: VehicleProfileRecord) -> String {
        (try? persistenceDigestHexThrowing(record)) ?? ""
    }

    /// Atomic forward CAS write under `lock`: writes `record` ONLY if the current persisted state
    /// still matches `expectedPreviousDigest` (`nil` = must still be absent; `some(h)` = must still exist with digest `h`).
    /// Protects user-created or externally edited custom vehicle names between snapshot and write.
    public func saveProfileForwardIfMatchingPreviousDigestThrowing(
        _ record: VehicleProfileRecord,
        for vehicleKey: String,
        expectedPreviousDigest: String?
    ) throws -> ForwardWriteOutcome {
        let key = Self.normalizeKey(vehicleKey)
        let name = record.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !name.isEmpty else { return .written }
        return try lock.withLock {
            var current = try loadAllLocked()
            let existing = current[key]
            if let expectedPrev = expectedPreviousDigest {
                guard let existing else {
                    return .concurrentConflict
                }
                let actualDigest = try Self.persistenceDigestHexThrowing(existing)
                guard actualDigest == expectedPrev else {
                    return .concurrentConflict
                }
            } else {
                guard existing == nil else {
                    return .concurrentConflict
                }
            }
            current[key] = VehicleProfileRecord(
                vehicleKey: key,
                displayName: name,
                batteryDeviceUUID: record.batteryDeviceUUID,
                updatedAt: record.updatedAt
            )
            try persistLocked(current)
            return .written
        }
    }

    /// Single-step atomic CAS replace/delete for transactional rollback.
    /// Applies `replacement` ONLY if the current persisted record's digest equals `expectedCurrentDigest`
    /// (or already matches `replacement` for idempotency).
    /// Returns `true` if applied or already at target state; `false` if externally modified/removed (preserved).
    @discardableResult
    public func replaceProfileIfMatchingDigestThrowing(
        _ replacement: VehicleProfileRecord?,
        for vehicleKey: String,
        expectedCurrentDigest: String
    ) throws -> Bool {
        let key = Self.normalizeKey(vehicleKey)
        guard !key.isEmpty else { return true }
        return try lock.withLock {
            var current = try loadAllLocked()
            let existing = current[key]
            if let replacement {
                let normalizedReplacement = VehicleProfileRecord(
                    vehicleKey: key,
                    displayName: replacement.displayName,
                    batteryDeviceUUID: replacement.batteryDeviceUUID,
                    updatedAt: replacement.updatedAt
                )
                guard let existing else {
                    return false
                }
                let existingDigest = try Self.persistenceDigestHexThrowing(existing)
                let replacementDigest = try Self.persistenceDigestHexThrowing(normalizedReplacement)
                if existingDigest == replacementDigest {
                    return true
                }
                guard existingDigest == expectedCurrentDigest else {
                    return false
                }
                current[key] = normalizedReplacement
            } else {
                guard let existing else {
                    return true
                }
                let existingDigest = try Self.persistenceDigestHexThrowing(existing)
                guard existingDigest == expectedCurrentDigest else {
                    return false
                }
                current.removeValue(forKey: key)
            }
            try persistLocked(current)
            return true
        }
    }

    // MARK: - Locked Helpers

    private func loadAllLocked() throws -> [String: VehicleProfileRecord] {
        let url = registryFileURL
        do {
            let data = try fileSystem.readData(from: url)
            let decoder = JSONDecoder()
            let decoded = try decoder.decode([String: VehicleProfileRecord].self, from: data)
            var normalized: [String: VehicleProfileRecord] = Dictionary(minimumCapacity: decoded.count)
            for (rawKey, rec) in decoded {
                let key = Self.normalizeKey(rec.vehicleKey.isEmpty ? rawKey : rec.vehicleKey)
                let name = rec.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty && !name.isEmpty {
                    normalized[key] = VehicleProfileRecord(
                        vehicleKey: key,
                        displayName: name,
                        batteryDeviceUUID: rec.batteryDeviceUUID,
                        updatedAt: rec.updatedAt
                    )
                }
            }
            return normalized
        } catch {
            if TripPersistenceError.isFileNotFoundError(error) {
                return [:]
            }
            if error is DecodingError {
                throw TripPersistenceError.corruptedFile(
                    fileName: url.lastPathComponent,
                    reason: error.localizedDescription
                )
            }
            throw TripPersistenceError.classify(error)
        }
    }

    private func persistLocked(_ profiles: [String: VehicleProfileRecord]) throws {
        let dir = registryFileURL.deletingLastPathComponent()
        try fileSystem.createDirectory(at: dir, fileProtection: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(profiles)
        try fileSystem.writeAtomic(data, to: registryFileURL, fileProtection: true)
    }
}
