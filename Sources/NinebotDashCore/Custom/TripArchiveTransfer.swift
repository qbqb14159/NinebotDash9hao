// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Cross-platform lossless backup bundle format (`.ndtrips.json`) shared 1:1 between iOS and Android.
/// Zero third-party ZIP dependency; plain UTF-8 JSON.
public struct TripBackupBundle: Codable, Equatable, Sendable {
    public static let currentBundleVersion = 1

    public let bundleVersion: Int
    public let exportedAt: TimeInterval
    public let sourcePlatform: String
    public let trips: [RecordedTrip]
    public let deletedSessionIds: [String]

    public init(
        bundleVersion: Int = TripBackupBundle.currentBundleVersion,
        exportedAt: TimeInterval = Date().timeIntervalSince1970,
        sourcePlatform: String = "ios",
        trips: [RecordedTrip],
        deletedSessionIds: [String] = []
    ) {
        self.bundleVersion = bundleVersion
        self.exportedAt = exportedAt
        self.sourcePlatform = sourcePlatform
        self.trips = trips
        self.deletedSessionIds = deletedSessionIds
    }
}

/// Detailed result of importing JSON / `.ndtrips.json` / `.gpx` data into `TripRecorderStore`.
public struct TripImportReport: Equatable, Sendable {
    public let detectedFormat: String
    public let importedCount: Int
    public let updatedCount: Int
    public let skippedDuplicateCount: Int
    public let skippedDeletedCount: Int
    public let failedCount: Int
    public let importedIds: [String]
    public let errors: [String]

    public init(
        detectedFormat: String,
        importedCount: Int = 0,
        updatedCount: Int = 0,
        skippedDuplicateCount: Int = 0,
        skippedDeletedCount: Int = 0,
        failedCount: Int = 0,
        importedIds: [String] = [],
        errors: [String] = []
    ) {
        self.detectedFormat = detectedFormat
        self.importedCount = importedCount
        self.updatedCount = updatedCount
        self.skippedDuplicateCount = skippedDuplicateCount
        self.skippedDeletedCount = skippedDeletedCount
        self.failedCount = failedCount
        self.importedIds = importedIds
        self.errors = errors
    }

    public var summaryText: String {
        var parts: [String] = []
        if importedCount > 0 { parts.append("新增 \(importedCount) 条") }
        if updatedCount > 0 { parts.append("更新 \(updatedCount) 条") }
        if skippedDuplicateCount > 0 { parts.append("跳过重复 \(skippedDuplicateCount) 条") }
        if skippedDeletedCount > 0 { parts.append("跳过已删除 \(skippedDeletedCount) 条") }
        if failedCount > 0 { parts.append("失败 \(failedCount) 条") }
        if parts.isEmpty {
            return "未导入任何新行程"
        }
        return parts.joined(separator: " · ")
    }
}

/// Cross-platform import/export engine supporting:
/// 1. Single `RecordedTrip` JSON (v1/v2 & legacy summary)
/// 2. Full `TripBackupBundle` JSON (`.ndtrips.json`)
/// 3. Standard external GPX 1.1 XML (`.gpx`)
public enum TripArchiveTransfer {

    // MARK: - Export

    public static func exportSingleTripJSON(_ trip: RecordedTrip) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(trip)
    }

    public static func exportSingleTripFile(
        _ trip: RecordedTrip,
        in directory: URL? = nil,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) throws -> URL {
        let dir = directory ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("NinebotDashExports", isDirectory: true)
        try fileSystem.createDirectory(at: dir, fileProtection: false)
        let fileURL = dir.appendingPathComponent(TripExportFormatter.suggestedFileName(for: trip, ext: "json"))
        let data = try exportSingleTripJSON(trip)
        try fileSystem.writeAtomic(data, to: fileURL, fileProtection: false)
        return fileURL
    }

    public static func exportBackupBundleJSON(
        from store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = nil,
        manualMarkerStore: TripManualMarkerStore? = nil,
        vehicleProfileStore: VehicleProfileRegistryStore? = nil,
        vehicleProfiles: [String: String]? = nil,
        includeTombstones: Bool = true,
        sourcePlatform: String = "ios",
        exportedAt: TimeInterval = Date().timeIntervalSince1970,
        bundleVersion: Int = ExtendedTripBackupBundle.maxSupportedBundleVersion
    ) throws -> Data {
        try BackupRestorePreviewEngine.exportExtendedBackupBundleJSON(
            from: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: manualMarkerStore,
            vehicleProfileStore: vehicleProfileStore,
            vehicleProfiles: vehicleProfiles,
            includeTombstones: includeTombstones,
            sourcePlatform: sourcePlatform,
            exportedAt: exportedAt,
            bundleVersion: bundleVersion
        )
    }

    public static func exportBackupBundleFile(
        from store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = nil,
        manualMarkerStore: TripManualMarkerStore? = nil,
        vehicleProfileStore: VehicleProfileRegistryStore? = nil,
        vehicleProfiles: [String: String]? = nil,
        includeTombstones: Bool = true,
        sourcePlatform: String = "ios",
        in directory: URL? = nil,
        exportedAt: TimeInterval = Date().timeIntervalSince1970,
        bundleVersion: Int = ExtendedTripBackupBundle.maxSupportedBundleVersion,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) throws -> URL {
        let dir = directory ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("NinebotDashExports", isDirectory: true)
        try fileSystem.createDirectory(at: dir, fileProtection: false)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = df.string(from: Date(timeIntervalSince1970: exportedAt))
        let fileURL = dir.appendingPathComponent("NinebotDash_Backup_\(stamp).ndtrips.json")
        let data = try exportBackupBundleJSON(
            from: store,
            sidecarStore: sidecarStore,
            manualMarkerStore: manualMarkerStore,
            vehicleProfileStore: vehicleProfileStore,
            vehicleProfiles: vehicleProfiles,
            includeTombstones: includeTombstones,
            sourcePlatform: sourcePlatform,
            exportedAt: exportedAt,
            bundleVersion: bundleVersion
        )
        try fileSystem.writeAtomic(data, to: fileURL, fileProtection: false)
        return fileURL
    }

    // MARK: - Import

    /// Production import entry point that snapshots `bindingState` (`epoch` + `scopeId`),
    /// checks local `Deleted/`, active-scope `SyncPendingDeletions/<scopeId>/` (`.preparing` + `.committed`),
    /// and `SyncConfirmedDeletions/<scopeId>/` with fail-closed I/O semantics, and re-verifies
    /// `bindingState.currentEpoch()` before each write so a concurrent folder switch/unbind aborts cleanly (R3-03 / R3-04).
    public static func importData(
        _ data: Data,
        fileName: String? = nil,
        into store: TripRecorderStore,
        allowOverwrite: Bool = false,
        bindingState: TripCloudBindingState,
        outboxStore: TripSyncOutboxStore? = nil
    ) -> TripImportReport {
        importDataInternal(
            data,
            fileName: fileName,
            into: store,
            allowOverwrite: allowOverwrite,
            outboxStore: outboxStore,
            activeSyncScopeId: nil,
            bindingState: bindingState
        )
    }

    public static func importData(
        _ data: Data,
        fileName: String? = nil,
        into store: TripRecorderStore,
        allowOverwrite: Bool = false,
        outboxStore: TripSyncOutboxStore? = nil,
        activeSyncScopeId: String? = nil
    ) -> TripImportReport {
        importDataInternal(
            data,
            fileName: fileName,
            into: store,
            allowOverwrite: allowOverwrite,
            outboxStore: outboxStore,
            activeSyncScopeId: activeSyncScopeId,
            bindingState: nil
        )
    }

    private static func importDataInternal(
        _ data: Data,
        fileName: String?,
        into store: TripRecorderStore,
        allowOverwrite: Bool,
        outboxStore: TripSyncOutboxStore?,
        activeSyncScopeId: String?,
        bindingState: TripCloudBindingState?
    ) -> TripImportReport {
        guard !data.isEmpty else {
            return TripImportReport(
                detectedFormat: "unknown",
                failedCount: 1,
                errors: ["导入文件为空"]
            )
        }

        let trimmedPrefix = String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = fileName.map { URL(fileURLWithPath: $0).pathExtension.lowercased() } ?? ""

        // 1. JSON path (TripBackupBundle or single RecordedTrip)
        if trimmedPrefix.hasPrefix("{") || ext == "json" {
            let decoder = JSONDecoder()
            if let bundle = try? decoder.decode(TripBackupBundle.self, from: data),
               bundle.bundleVersion >= 1 {
                return ingestTrips(
                    bundle.trips,
                    detectedFormat: "backup_bundle",
                    into: store,
                    allowOverwrite: allowOverwrite,
                    outboxStore: outboxStore,
                    activeSyncScopeId: activeSyncScopeId,
                    bindingState: bindingState
                )
            }
            if let singleTrip = TripRecorderStore.decodeValidTrip(from: data) {
                return ingestTrips(
                    [singleTrip],
                    detectedFormat: "single_trip",
                    into: store,
                    allowOverwrite: allowOverwrite,
                    outboxStore: outboxStore,
                    activeSyncScopeId: activeSyncScopeId,
                    bindingState: bindingState
                )
            }
            // If it was XML disguised or failed JSON, fall through to GPX only if starts with '<'
            if !trimmedPrefix.hasPrefix("<") {
                return TripImportReport(
                    detectedFormat: "unknown",
                    failedCount: 1,
                    errors: ["JSON 解析失败或不符合 NinebotDash 行程/备份包格式"]
                )
            }
        }

        // 2. GPX 1.1 XML path
        if trimmedPrefix.hasPrefix("<") || ext == "gpx" {
            switch GPXTripParser.parse(data: data, fileName: fileName) {
            case .success(let gpxTrip):
                return ingestTrips(
                    [gpxTrip],
                    detectedFormat: "gpx",
                    into: store,
                    allowOverwrite: allowOverwrite,
                    outboxStore: outboxStore,
                    activeSyncScopeId: activeSyncScopeId,
                    bindingState: bindingState
                )
            case .failure(let err):
                return TripImportReport(
                    detectedFormat: "gpx",
                    failedCount: 1,
                    errors: [err.localizedDescription]
                )
            }
        }

        return TripImportReport(
            detectedFormat: "unknown",
            failedCount: 1,
            errors: ["不支持的文件格式（仅支持单条行程 JSON、.ndtrips.json 备份包或标准 GPX 文件）"]
        )
    }

    private static func ingestTrips(
        _ trips: [RecordedTrip],
        detectedFormat: String,
        into store: TripRecorderStore,
        allowOverwrite: Bool,
        outboxStore: TripSyncOutboxStore? = nil,
        activeSyncScopeId: String? = nil,
        bindingState: TripCloudBindingState? = nil
    ) -> TripImportReport {
        let initialBinding = bindingState?.snapshot()
        if initialBinding?.isPendingResolution == true {
            return TripImportReport(
                detectedFormat: detectedFormat,
                failedCount: max(1, trips.count),
                errors: ["同步文件夹尚未完成首次解析，请先完成同步初始化后再导入行程以防止已删除行程复活"]
            )
        }
        let resolvedScopeId: String? = bindingState != nil ? initialBinding?.scopeId : activeSyncScopeId

        // R3-04: Fail-closed reading of local `Deleted/` tombstones.
        // Only ENOENT returns empty; EIO/EACCES/corrupted markers abort import with zero writes.
        var settledDeletedIds: Set<String>
        switch TripFolderSyncEngine.readTombstonesOutcome(
            in: store.directoryURL,
            fileSystem: store.underlyingFileSystem
        ) {
        case .loaded(let set):
            settledDeletedIds = set
        case .ioFailure(let err):
            return TripImportReport(
                detectedFormat: detectedFormat,
                failedCount: max(1, trips.count),
                errors: ["读取本地删除标记失败，已中止导入以防止已删除行程复活：\(err.userFacingMessage)"]
            )
        }

        // Active-scope cloud deletion markers:
        // - `pendingDeletionIds`: unpushed `.preparing` + `.committed` deletions in active scope.
        //   Always blocked even when `allowOverwrite == true` to prevent racing with an in-flight cloud delete.
        // - `settledDeletedIds`: local `Deleted/` + active scope `SyncConfirmedDeletions/<scopeId>/`.
        //   Blocked on normal import (`allowOverwrite == false`), overridden on explicit restore (`allowOverwrite == true`).
        var pendingDeletionIds: Set<String> = []
        if let scopeId = resolvedScopeId, !scopeId.isEmpty {
            let outbox = outboxStore ?? TripSyncOutboxStore(
                storageDirectory: store.directoryURL,
                fileSystem: store.underlyingFileSystem
            )
            switch outbox.pendingDeletionRecordsOutcome(scopeId: scopeId) {
            case .loaded(let records):
                pendingDeletionIds.formUnion(records.map(\.sessionId))
            case .ioFailure(let err):
                return TripImportReport(
                    detectedFormat: detectedFormat,
                    failedCount: max(1, trips.count),
                    errors: ["读取当前同步目录待删除队列失败，已中止导入：\(err.userFacingMessage)"]
                )
            }
            switch outbox.confirmedDeletionsOutcome(scopeId: scopeId) {
            case .loaded(let set):
                settledDeletedIds.formUnion(set)
            case .ioFailure(let err):
                return TripImportReport(
                    detectedFormat: detectedFormat,
                    failedCount: max(1, trips.count),
                    errors: ["读取当前同步目录已确认删除记录失败，已中止导入：\(err.userFacingMessage)"]
                )
            }
        }

        if let bindingState, let initialBinding, bindingState.currentEpoch() != initialBinding.epoch {
            return TripImportReport(
                detectedFormat: detectedFormat,
                failedCount: max(1, trips.count),
                errors: ["同步目录绑定状态在导入准备期间发生变化，已中止导入以避免跨目录误写"]
            )
        }

        var importedCount = 0
        var updatedCount = 0
        var skippedDuplicateCount = 0
        var skippedDeletedCount = 0
        var failedCount = 0
        var importedIds: [String] = []
        var errors: [String] = []

        for (index, trip) in trips.enumerated() {
            if let bindingState, let initialBinding, bindingState.currentEpoch() != initialBinding.epoch {
                let remaining = trips.count - index
                failedCount += remaining
                errors.append("同步目录绑定状态在导入过程中发生变化，已中止剩余 \(remaining) 条行程导入")
                break
            }

            guard TripRecorderStore.isValidRecordedTrip(trip) else {
                failedCount += 1
                errors.append("行程字段校验失败（id: \(trip.id)）")
                continue
            }

            if pendingDeletionIds.contains(trip.id) {
                skippedDeletedCount += 1
                continue
            }

            if settledDeletedIds.contains(trip.id) && !allowOverwrite {
                skippedDeletedCount += 1
                continue
            }

            switch store.findValidFormalTrip(sessionId: trip.id) {
            case .valid(let existing):
                let shouldUpdate: Bool
                if allowOverwrite {
                    shouldUpdate = true
                } else if detectedFormat == "gpx" {
                    // GPX session IDs are content-addressed over all trackpoints & timestamps;
                    // re-importing the same GPX track without allowOverwrite is always a duplicate.
                    shouldUpdate = false
                } else {
                    shouldUpdate = TripFolderSyncEngine.compareFreshness(trip, existing) > 0
                }
                if shouldUpdate {
                    if let bindingState, let initialBinding, bindingState.currentEpoch() != initialBinding.epoch {
                        let remaining = trips.count - index
                        failedCount += remaining
                        errors.append("同步目录绑定状态在导入写入前发生变化，已中止剩余 \(remaining) 条行程导入")
                        break
                    }
                    do {
                        _ = try store.save(trip, bypassMinimumDistance: true)
                        updatedCount += 1
                        importedIds.append(trip.id)
                    } catch {
                        failedCount += 1
                        errors.append("更新行程失败(\(trip.id)): \(error.localizedDescription)")
                    }
                } else {
                    skippedDuplicateCount += 1
                }

            case .notFound:
                if detectedFormat == "gpx",
                   let legacyId = GPXDeterministicFingerprint.legacyV1SessionId(from: trip.trackPoints),
                   legacyId != trip.id,
                   case .valid(let existingLegacy) = store.findValidFormalTrip(sessionId: legacyId),
                   GPXDeterministicFingerprint.matchesSameTrajectory(trip, existingLegacy) {
                    if allowOverwrite {
                        if let bindingState, let initialBinding, bindingState.currentEpoch() != initialBinding.epoch {
                            let remaining = trips.count - index
                            failedCount += remaining
                            errors.append("同步目录绑定状态在导入写入前发生变化，已中止剩余 \(remaining) 条行程导入")
                            break
                        }
                        do {
                            let updatedLegacy = GPXDeterministicFingerprint.replacingTripId(trip, with: legacyId)
                            _ = try store.save(updatedLegacy, bypassMinimumDistance: true)
                            updatedCount += 1
                            importedIds.append(legacyId)
                        } catch {
                            failedCount += 1
                            errors.append("更新行程失败(\(legacyId)): \(error.localizedDescription)")
                        }
                    } else {
                        skippedDuplicateCount += 1
                    }
                    continue
                }
                if let bindingState, let initialBinding, bindingState.currentEpoch() != initialBinding.epoch {
                    let remaining = trips.count - index
                    failedCount += remaining
                    errors.append("同步目录绑定状态在导入写入前发生变化，已中止剩余 \(remaining) 条行程导入")
                    break
                }
                do {
                    _ = try store.save(trip, bypassMinimumDistance: true)
                    importedCount += 1
                    importedIds.append(trip.id)
                } catch {
                    failedCount += 1
                    errors.append("保存行程失败(\(trip.id)): \(error.localizedDescription)")
                }

            case .corrupted(let reason):
                if allowOverwrite {
                    if let bindingState, let initialBinding, bindingState.currentEpoch() != initialBinding.epoch {
                        let remaining = trips.count - index
                        failedCount += remaining
                        errors.append("同步目录绑定状态在导入写入前发生变化，已中止剩余 \(remaining) 条行程导入")
                        break
                    }
                    do {
                        _ = try store.save(trip, bypassMinimumDistance: true)
                        updatedCount += 1
                        importedIds.append(trip.id)
                    } catch {
                        failedCount += 1
                        errors.append("覆盖损坏行程失败(\(trip.id)): \(error.localizedDescription)")
                    }
                } else {
                    failedCount += 1
                    errors.append("本地行程文件损坏已保护，未盲目覆盖(\(trip.id)): \(reason)")
                }

            case .ioFailure(let ioErr):
                failedCount += 1
                errors.append("读取本地行程冲突状态失败(\(trip.id)): \(ioErr.userFacingMessage)")
            }
        }

        let sourceFile = detectedFormat
        if failedCount > 0 {
            for errMsg in errors {
                CustomDiagnosticLogStore.shared.warn(
                    .tripIO,
                    "trip_import_item_failed",
                    "行程导入单条失败: \(errMsg)",
                    kv: [
                        "file": sourceFile,
                        "format": detectedFormat,
                        "reason": errMsg,
                    ]
                )
            }
        }
        CustomDiagnosticLogStore.shared.info(
            .tripIO,
            "trip_import_completed",
            "行程导入完成: \(detectedFormat) 新增=\(importedCount) 更新=\(updatedCount) 失败=\(failedCount)",
            kv: [
                "file": sourceFile,
                "format": detectedFormat,
                "imported": "\(importedCount)",
                "updated": "\(updatedCount)",
                "dup": "\(skippedDuplicateCount)",
                "deleted": "\(skippedDeletedCount)",
                "failed": "\(failedCount)",
            ]
        )

        return TripImportReport(
            detectedFormat: detectedFormat,
            importedCount: importedCount,
            updatedCount: updatedCount,
            skippedDuplicateCount: skippedDuplicateCount,
            skippedDeletedCount: skippedDeletedCount,
            failedCount: failedCount,
            importedIds: importedIds,
            errors: errors
        )
    }
}

/// Cross-platform deterministic GPX session fingerprint generator.
/// - When ALL trackpoints have explicit `<time>` timestamps, preserves the legacy v1 format
///   `%.5f_%.5f_%.0f_%.0f_%d` so previously imported timestamped GPX files keep identical IDs.
/// - When ANY trackpoint lacks `<time>`, uses the v2 trajectory fingerprint across all points
///   (`v2|n=<count>|lat5,lon5,ele1,time3;...`) so timestampless / partial GPX files are
///   100% deterministic across import times and collision-resistant across different paths.
public enum GPXDeterministicFingerprint {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public static func sessionIdForTesting(
        points: [(lat: Double, lon: Double, ele: Double?, time: TimeInterval?)]
    ) -> String {
        sessionId(points: points)
    }

    private static func formatFixedHalfEven(_ value: Double, decimals: Int) -> String {
        let clean = (value == 0.0) ? 0.0 : value
        return String(format: "%.\(decimals)f", locale: posixLocale, clean)
    }

    public static func sessionId(
        points: [(lat: Double, lon: Double, ele: Double?, time: TimeInterval?)]
    ) -> String {
        guard !points.isEmpty else {
            return "gpx-empty"
        }

        var parts: [String] = []
        parts.reserveCapacity(points.count)
        for pt in points {
            let latStr = formatFixedHalfEven(pt.lat.isFinite ? pt.lat : 0.0, decimals: 5)
            let lonStr = formatFixedHalfEven(pt.lon.isFinite ? pt.lon : 0.0, decimals: 5)
            let eleStr = pt.ele.flatMap { $0.isFinite ? formatFixedHalfEven($0, decimals: 1) : nil } ?? ""
            let timeStr = pt.time.flatMap { $0.isFinite ? formatFixedHalfEven($0, decimals: 3) : nil } ?? ""
            parts.append("\(latStr),\(lonStr),\(eleStr),\(timeStr)")
        }
        let canonical = "v2|n=\(points.count)|\(parts.joined(separator: ";"))"
        return "gpx-\(fnv1a64Hex(canonical))"
    }

    public static func legacyV1SessionId(
        points: [(lat: Double, lon: Double, ele: Double?, time: TimeInterval?)]
    ) -> String? {
        guard let first = points.first, let last = points.last else { return nil }
        guard points.allSatisfy({ $0.time?.isFinite == true }),
              let firstT = first.time, let lastT = last.time else {
            return nil
        }
        let startedAt = firstT
        let endedAt = max(startedAt, lastT)
        let legacy = String(
            format: "%.5f_%.5f_%.0f_%.0f_%d",
            locale: posixLocale,
            first.lat,
            first.lon,
            startedAt,
            endedAt,
            points.count
        )
        return "gpx-\(fnv1a64Hex(legacy))"
    }

    public static func legacyV1SessionId(from trackPoints: [TripTrackPoint]) -> String? {
        let pts = trackPoints.map { (lat: $0.latitude, lon: $0.longitude, ele: Optional($0.altitudeMeters), time: Optional($0.timestamp)) }
        return legacyV1SessionId(points: pts)
    }

    public static func matchesSameTrajectory(_ a: RecordedTrip, _ b: RecordedTrip) -> Bool {
        guard a.trackPoints.count == b.trackPoints.count, !a.trackPoints.isEmpty else { return false }
        for (pa, pb) in zip(a.trackPoints, b.trackPoints) {
            if abs(pa.latitude - pb.latitude) > 1e-5 { return false }
            if abs(pa.longitude - pb.longitude) > 1e-5 { return false }
            if abs(pa.altitudeMeters - pb.altitudeMeters) > 0.15 { return false }
            if abs(pa.timestamp - pb.timestamp) > 0.002 { return false }
        }
        return true
    }

    public static func replacingTripId(_ trip: RecordedTrip, with newId: String) -> RecordedTrip {
        let s = trip.summary
        let updatedSummary = CustomTripArchiveSummary(
            id: newId,
            startedAt: s.startedAt,
            endedAt: s.endedAt,
            distanceKm: s.distanceKm,
            durationSec: s.durationSec,
            maxSpeedKmh: s.maxSpeedKmh,
            avgSpeedKmh: s.avgSpeedKmh,
            peakPowerWatts: s.peakPowerWatts,
            peakRegenWatts: s.peakRegenWatts,
            consumedWh: s.consumedWh,
            regenWh: s.regenWh,
            avgWhPerKm: s.avgWhPerKm,
            maxCellDeltaMv: s.maxCellDeltaMv,
            maxCellTempC: s.maxCellTempC,
            maxMosTempC: s.maxMosTempC,
            archiveReason: s.archiveReason,
            movingDurationSec: s.movingDurationSec,
            movingAvgSpeedKmh: s.movingAvgSpeedKmh,
            elevationGainMeters: s.elevationGainMeters,
            elevationLossMeters: s.elevationLossMeters,
            startSocPercent: s.startSocPercent,
            endSocPercent: s.endSocPercent,
            startVoltageV: s.startVoltageV,
            endVoltageV: s.endVoltageV,
            peakDischargeCurrentA: s.peakDischargeCurrentA,
            peakChargeCurrentA: s.peakChargeCurrentA,
            minFrontTireBar: s.minFrontTireBar,
            minRearTireBar: s.minRearTireBar,
            weatherText: s.weatherText,
            ambientTempC: s.ambientTempC,
            bmsConsumedAhDelta: s.bmsConsumedAhDelta,
            note: s.note,
            updatedAt: s.updatedAt
        )
        return RecordedTrip(
            schemaVersion: trip.schemaVersion,
            summary: updatedSummary,
            trackPoints: trip.trackPoints,
            segments: trip.segments,
            editLineage: trip.editLineage
        )
    }

    public static func fnv1a64Hex(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}

// MARK: - GPX 1.1 Parser

internal enum GPXParseError: LocalizedError {
    case invalidXML
    case noValidTrackPoints

    var errorDescription: String? {
        switch self {
        case .invalidXML: return "GPX XML 解析失败"
        case .noValidTrackPoints: return "GPX 文件中未找到有效的经纬度轨迹点"
        }
    }
}

internal final class GPXTripParser: NSObject, XMLParserDelegate {
    private struct RawPoint {
        var lat: Double
        var lon: Double
        var segmentIndex: Int = 0
        var ele: Double = 0
        var hasEle: Bool = false
        var time: TimeInterval?
        var speedKmh: Double?
        var powerWatts: Double?
        var cellDeltaMv: Int?
        var voltageV: Double?
        var currentA: Double?
        var socPercent: Int?
        var gearRaw: Int?
    }

    private var rawPoints: [RawPoint] = []
    private var currentPoint: RawPoint?
    private var currentSegmentIndex: Int = 0
    private var seenTrksegCount: Int = 0
    private var currentText: String = ""
    private var inMetadata: Bool = false
    private var metadataNote: String?
    private var metadataTitle: String?
    private var parseFailed: Bool = false

    static func parse(data: Data, fileName: String?) -> Result<RecordedTrip, GPXParseError> {
        let delegate = GPXTripParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), !delegate.parseFailed else {
            return .failure(.invalidXML)
        }
        guard !delegate.rawPoints.isEmpty else {
            return .failure(.noValidTrackPoints)
        }
        return .success(delegate.buildRecordedTrip(fileName: fileName))
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentText = ""
        let local = Self.stripNamespace(elementName)
        if local == "metadata" {
            inMetadata = true
        } else if local == "trkseg" {
            seenTrksegCount += 1
            currentSegmentIndex = seenTrksegCount
        } else if local == "trkpt" {
            if let latStr = attributeDict["lat"],
               let lonStr = attributeDict["lon"],
               let lat = Double(latStr),
               let lon = Double(lonStr),
               TripGeoMath.isValidCoordinate(latitude: lat, longitude: lon) {
                currentPoint = RawPoint(lat: lat, lon: lon, segmentIndex: currentSegmentIndex)
            } else {
                currentPoint = nil
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = Self.stripNamespace(elementName)
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if local == "metadata" {
            inMetadata = false
        } else if inMetadata && currentPoint == nil {
            if local == "note", !text.isEmpty {
                metadataNote = text
            } else if local == "name", !text.isEmpty, metadataTitle == nil {
                metadataTitle = text
            }
        } else if var pt = currentPoint {
            switch local {
            case "ele":
                if let v = Double(text), v.isFinite {
                    pt.ele = v
                    pt.hasEle = true
                }
            case "time":
                if let ts = Self.parseISO8601(text) {
                    pt.time = ts
                }
            case "speed_kmh":
                if let v = Double(text), v.isFinite { pt.speedKmh = max(0, v) }
            case "power_w":
                if let v = Double(text), v.isFinite { pt.powerWatts = v }
            case "cell_delta_mv":
                if let v = Int(text), v >= 0 { pt.cellDeltaMv = v }
            case "voltage_v":
                if let v = Double(text), v.isFinite { pt.voltageV = v }
            case "current_a":
                if let v = Double(text), v.isFinite { pt.currentA = v }
            case "soc_pct":
                if let v = Int(text) { pt.socPercent = v }
            case "gear_raw":
                if let v = Int(text) { pt.gearRaw = v }
            case "trkpt":
                rawPoints.append(pt)
                currentPoint = nil
                currentText = ""
                return
            default:
                break
            }
            currentPoint = pt
        }
        currentText = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        parseFailed = true
    }

    private func buildRecordedTrip(fileName: String?) -> RecordedTrip {
        let fallbackStart = Date().timeIntervalSince1970 - Double(rawPoints.count)
        let resolvedTimestamps = Self.resolveTimestamps(
            rawTimes: rawPoints.map(\.time),
            fallbackStart: fallbackStart
        )
        let baseStart = resolvedTimestamps.first ?? fallbackStart

        var trackPoints: [TripTrackPoint] = []
        trackPoints.reserveCapacity(rawPoints.count)

        var totalDistanceMeters = 0.0
        var movingDurationSec = 0.0
        var maxSpeedKmh = 0.0
        var peakPowerW = 0.0
        var peakRegenW = 0.0
        var maxCellDeltaMv: Int?
        var elevAccumulator = RideElevationAccumulator(
            hysteresisOverrideMeters: RideElevationAccumulator.defaultElevationHysteresisMeters,
            maxContinuousGapSec: 120.0
        )

        var prevPoint: (lat: Double, lon: Double, ts: TimeInterval)?
        var prevSegmentIndex: Int?
        for (idx, raw) in rawPoints.enumerated() {
            if let prevSeg = prevSegmentIndex, raw.segmentIndex != prevSeg {
                prevPoint = nil
                elevAccumulator.breakContinuity()
            }
            prevSegmentIndex = raw.segmentIndex

            let ts = resolvedTimestamps[idx]
            var speedKmh = raw.speedKmh ?? 0.0

            if let prev = prevPoint {
                let segMeters = TripGeoMath.haversineMeters(
                    lat1: prev.lat, lon1: prev.lon,
                    lat2: raw.lat, lon2: raw.lon
                )
                let dt = max(0.0, ts - prev.ts)
                if segMeters < 5000.0 {
                    totalDistanceMeters += segMeters
                }
                if raw.speedKmh == nil, dt > 0.2 {
                    let derived = (segMeters / dt) * 3.6
                    if derived.isFinite && derived <= 160.0 {
                        speedKmh = derived
                    }
                }
                if speedKmh >= 2.0 && dt > 0 && dt <= 60.0 {
                    movingDurationSec += dt
                }
            }

            if raw.hasEle {
                let elevSpeedKmh: Double? = (prevPoint == nil && raw.speedKmh == nil) ? nil : speedKmh
                _ = elevAccumulator.ingest(
                    altitudeMeters: raw.ele,
                    source: .gps,
                    speedKmh: elevSpeedKmh,
                    timestamp: ts,
                    treatZeroAsInvalid: true
                )
            } else {
                elevAccumulator.breakContinuity()
            }

            if speedKmh > maxSpeedKmh { maxSpeedKmh = speedKmh }
            if let p = raw.powerWatts {
                if p > peakPowerW { peakPowerW = p }
                if p < 0 && (-p) > peakRegenW { peakRegenW = -p }
            }
            if let dmv = raw.cellDeltaMv {
                maxCellDeltaMv = max(maxCellDeltaMv ?? 0, dmv)
            }

            trackPoints.append(
                TripTrackPoint(
                    timestamp: ts,
                    latitude: raw.lat,
                    longitude: raw.lon,
                    altitudeMeters: raw.ele,
                    speedKmh: speedKmh,
                    powerWatts: raw.powerWatts,
                    cellDeltaMv: raw.cellDeltaMv,
                    voltageV: raw.voltageV,
                    currentA: raw.currentA,
                    socPercent: raw.socPercent,
                    gearRaw: raw.gearRaw
                )
            )
            prevPoint = (raw.lat, raw.lon, ts)
        }

        let startedAt = trackPoints.first?.timestamp ?? baseStart
        let endedAt = max(startedAt, trackPoints.last?.timestamp ?? startedAt)
        let durationSec = max(0.0, endedAt - startedAt)
        let distanceKm = totalDistanceMeters / 1000.0
        let avgSpeedKmh = durationSec >= 1.0 ? (distanceKm / (durationSec / 3600.0)) : 0.0
        let movingAvg: Double? = movingDurationSec >= 1.0 ? (distanceKm / (movingDurationSec / 3600.0)) : nil

        let startSoc = trackPoints.first(where: { $0.socPercent != nil })?.socPercent
        let endSoc = trackPoints.last(where: { $0.socPercent != nil })?.socPercent
        let startVoltage = trackPoints.first(where: { $0.voltageV != nil })?.voltageV
        let endVoltage = trackPoints.last(where: { $0.voltageV != nil })?.voltageV

        // Deterministic session ID so re-importing the same GPX is 100% idempotent.
        let fingerprintPoints = rawPoints.map { raw in
            (lat: raw.lat, lon: raw.lon, ele: raw.hasEle ? raw.ele : nil, time: raw.time)
        }
        let sessionId = GPXDeterministicFingerprint.sessionId(points: fingerprintPoints)

        let resolvedNote: String? = {
            if let metadataNote, !metadataNote.isEmpty { return metadataNote }
            if let metadataTitle, !metadataTitle.isEmpty { return "GPX 导入：\(metadataTitle)" }
            if let fileName, !fileName.isEmpty { return "GPX 导入：\(fileName)" }
            return "外部 GPX 导入"
        }()

        let summary = CustomTripArchiveSummary(
            id: sessionId,
            startedAt: startedAt,
            endedAt: endedAt,
            distanceKm: distanceKm,
            durationSec: durationSec,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeedKmh,
            peakPowerWatts: peakPowerW,
            peakRegenWatts: peakRegenW,
            consumedWh: 0,
            regenWh: 0,
            avgWhPerKm: nil,
            maxCellDeltaMv: maxCellDeltaMv,
            maxCellTempC: nil,
            maxMosTempC: nil,
            archiveReason: "gpx_import",
            movingDurationSec: movingDurationSec > 0 ? movingDurationSec : nil,
            movingAvgSpeedKmh: movingAvg,
            elevationGainMeters: elevAccumulator.validSampleCount > 0 ? elevAccumulator.gainMeters : nil,
            elevationLossMeters: elevAccumulator.validSampleCount > 0 ? elevAccumulator.lossMeters : nil,
            startSocPercent: startSoc,
            endSocPercent: endSoc,
            startVoltageV: startVoltage,
            endVoltageV: endVoltage,
            peakDischargeCurrentA: nil,
            peakChargeCurrentA: nil,
            minFrontTireBar: nil,
            minRearTireBar: nil,
            weatherText: nil,
            ambientTempC: nil,
            bmsConsumedAhDelta: nil,
            note: resolvedNote,
            updatedAt: endedAt
        )
        let segmentDescriptors = TripSegmentDescriptor.buildFromSegmentIds(
            points: trackPoints,
            segmentIds: rawPoints.map(\.segmentIndex)
        )
        return RecordedTrip(
            schemaVersion: RecordedTrip.currentSchemaVersion,
            summary: summary,
            trackPoints: trackPoints,
            segments: segmentDescriptors
        )
    }

    private static func resolveTimestamps(rawTimes: [TimeInterval?], fallbackStart: TimeInterval) -> [TimeInterval] {
        guard !rawTimes.isEmpty else { return [] }
        guard let firstTimedIdx = rawTimes.firstIndex(where: { $0?.isFinite == true }),
              let firstTime = rawTimes[firstTimedIdx] else {
            return rawTimes.indices.map { fallbackStart + Double($0) }
        }
        var out = Array(repeating: 0.0, count: rawTimes.count)
        for i in 0..<firstTimedIdx {
            out[i] = firstTime - Double(firstTimedIdx - i)
        }
        var lastTimedIdx = firstTimedIdx
        out[firstTimedIdx] = firstTime
        var i = firstTimedIdx + 1
        while i < rawTimes.count {
            if let t = rawTimes[i], t.isFinite {
                out[i] = t
                lastTimedIdx = i
                i += 1
            } else {
                var nextTimedIdx = i + 1
                while nextTimedIdx < rawTimes.count {
                    if let nt = rawTimes[nextTimedIdx], nt.isFinite { break }
                    nextTimedIdx += 1
                }
                let prevTime = out[lastTimedIdx]
                if nextTimedIdx < rawTimes.count, let nextTime = rawTimes[nextTimedIdx], nextTime > prevTime {
                    let span = Double(nextTimedIdx - lastTimedIdx)
                    for j in i..<nextTimedIdx {
                        out[j] = prevTime + (nextTime - prevTime) * Double(j - lastTimedIdx) / span
                    }
                } else {
                    for j in i..<nextTimedIdx {
                        out[j] = prevTime + Double(j - lastTimedIdx)
                    }
                }
                i = nextTimedIdx
            }
        }
        return out
    }

    private static func stripNamespace(_ name: String) -> String {
        if let idx = name.lastIndex(of: ":") {
            return String(name[name.index(after: idx)...]).lowercased()
        }
        return name.lowercased()
    }

    private static func parseISO8601(_ raw: String) -> TimeInterval? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) {
            return d.timeIntervalSince1970
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: raw) {
            return d.timeIntervalSince1970
        }
        return nil
    }

    private static func fnv1a64Hex(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
