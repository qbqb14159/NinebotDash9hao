// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

import Foundation

/// Thread-safe on-disk sandbox store & in-memory `FluxModuleInstance` cache for hot-loaded themes.
///
/// Storage layout under `<baseDirectory>`:
///   - `installed_index.json`
///   - `<installId>/theme.json`
///   - `<installId>/<entryFile>` (flattened basename `.swift`)
///   - `<installId>/program.fluxbc` (engine-versioned compiled cache keyed by source SHA-256)
///   - `<installId>/preview.<ext>` (optional)
///   - `<installId>/assets/<spriteKey>.<ext>` (optional)
public final class HotThemeStore: @unchecked Sendable {
    private static let txNamespaceName = ".tx"
    private static let txIdFileName = ".install_tx_id"

    private let baseDirectory: URL
    private let txRootURL: URL
    private let txStagingRootURL: URL
    private let txBackupsRootURL: URL
    private let indexFileURL: URL
    private let indexBackupURL: URL
    private let lock = NSLock()
    private var installedMap: [String: InstalledHotTheme] = [:]
    private var installedOrder: [String] = []
    private var runtimeInstances: [String: FluxModuleInstance] = [:]
    private var lastErrors: [String: String] = [:]
    private var assetURLCache: [String: [String: URL]] = [:]

    /// Optional callback invoked when a theme is installed, updated, or removed (passes `installId`).
    public var onChange: ((String) -> Void)?

    /// Optional test-only fault hooks for transactional failure & crash-recovery verification.
    internal var faultBeforeStagingWrite: (() throws -> Void)?
    internal var faultBeforeBackupMove: (() throws -> Void)?
    internal var faultBeforeTargetMove: (() throws -> Void)?
    internal var faultBeforeIndexCommit: (() throws -> Void)?

    public static func defaultDirectory() -> URL {
        let fm = FileManager.default
        let appSupport = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        return appSupport
            .appendingPathComponent("NinebotDash", isDirectory: true)
            .appendingPathComponent("hot_themes", isDirectory: true)
    }

    public init(baseDirectory: URL = HotThemeStore.defaultDirectory()) {
        self.baseDirectory = baseDirectory
        self.txRootURL = baseDirectory.appendingPathComponent(Self.txNamespaceName, isDirectory: true)
        self.txStagingRootURL = txRootURL.appendingPathComponent("staging", isDirectory: true)
        self.txBackupsRootURL = txRootURL.appendingPathComponent("backups", isDirectory: true)
        self.indexFileURL = baseDirectory.appendingPathComponent("installed_index.json")
        self.indexBackupURL = txRootURL.appendingPathComponent("index.bak")
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: txStagingRootURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: txBackupsRootURL, withIntermediateDirectories: true)
        recoverPendingTransactionsOnStartup()
        loadIndexFromDisk()
    }

    // MARK: - Catalog & Queries

    public func installedThemes() -> [InstalledHotTheme] {
        lock.withLock {
            installedOrder.compactMap { installedMap[$0] }
        }
    }

    public func installedTheme(for installId: String) -> InstalledHotTheme? {
        lock.withLock { installedMap[installId] }
    }

    public func isInstalled(_ installId: String) -> Bool {
        lock.withLock { installedMap[installId] != nil }
    }

    public func descriptor(for selection: ThemeSelection) -> AnyThemeDescriptor {
        switch selection {
        case .builtin(let theme):
            return AnyThemeDescriptor(builtin: theme)
        case .hot(let installId):
            if let installed = installedTheme(for: installId) {
                return AnyThemeDescriptor(hot: installed)
            }
            return AnyThemeDescriptor(builtin: .cyberSport)
        }
    }

    public func allDescriptors(updateVersions: [String: String] = [:]) -> [AnyThemeDescriptor] {
        var list = DashboardTheme.allCases.map { AnyThemeDescriptor(builtin: $0) }
        for item in installedThemes() {
            let upd = updateVersions[item.installId]
            list.append(AnyThemeDescriptor(
                hot: item,
                hasUpdate: upd != nil,
                availableUpdateVersion: upd
            ))
        }
        return list
    }

    public func lastRuntimeError(for installId: String) -> String? {
        lock.withLock { lastErrors[installId] }
    }

    public func recordRuntimeError(_ message: String?, for installId: String) {
        lock.withLock {
            if let message, !message.isEmpty {
                lastErrors[installId] = message
            } else {
                lastErrors.removeValue(forKey: installId)
            }
        }
    }

    public func previewImageURL(for installId: String) -> URL? {
        let dir = themeDir(for: installId)
        for ext in ["jpg", "jpeg", "png", "webp"] {
            let url = dir.appendingPathComponent("preview.\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// Resolves a scoped sprite key `"__hot__/<installId>/<spriteName>"` to its sandboxed file URL.
    public func resolveAssetURL(scopedKey: String) -> URL? {
        let prefix = "__hot__/"
        guard scopedKey.hasPrefix(prefix) else { return nil }
        let rest = String(scopedKey.dropFirst(prefix.count))
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let installId = String(rest[..<slash])
        let spriteName = String(rest[rest.index(after: slash)...])
        guard !installId.isEmpty, !spriteName.isEmpty, !spriteName.contains(".."), !spriteName.contains("/") else {
            return nil
        }

        let cached: URL? = lock.withLock {
            if let map = assetURLCache[installId] {
                return map[spriteName]
            }
            return nil
        }
        if let cached { return cached }

        let assetsDir = themeDir(for: installId).appendingPathComponent("assets", isDirectory: true)
        var map: [String: URL] = [:]
        if let files = try? FileManager.default.contentsOfDirectory(
            at: assetsDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in files {
                let ext = url.pathExtension.lowercased()
                guard HotThemeQuota.allowedImageExtensions.contains(ext) else { continue }
                let key = url.deletingPathExtension().lastPathComponent
                if map[key] == nil {
                    map[key] = url
                }
            }
        }
        lock.withLock {
            assetURLCache[installId] = map
        }
        return map[spriteName]
    }

    // MARK: - Executable Loading & Compilation Cache

    public func executable(for installId: String) -> FluxModuleInstance? {
        if let cached = lock.withLock({ runtimeInstances[installId] }) {
            return cached
        }
        guard let record = installedTheme(for: installId) else { return nil }
        let dir = themeDir(for: installId)
        let swiftURL = dir.appendingPathComponent("theme.swift")
        let cacheURL = dir.appendingPathComponent("program.fluxbc")

        var program: FluxProgram? = nil
        if let cacheData = try? Data(contentsOf: cacheURL) {
            program = FluxProgram.decodeCacheData(cacheData, expectedSha256: record.sourceSha256)
        }
        if program == nil {
            guard let source = try? String(contentsOf: swiftURL, encoding: .utf8) else {
                recordRuntimeError("无法读取主题源码文件", for: installId)
                return nil
            }
            do {
                let compiled = try FluxCompiler.compile(
                    source: source,
                    entryName: record.manifest.entry,
                    nitroEntryName: record.manifest.nitroEntry
                )
                program = compiled
                if let encoded = try? compiled.encodeCacheData() {
                    try? encoded.write(to: cacheURL, options: .atomic)
                }
            } catch {
                recordRuntimeError(error.localizedDescription, for: installId)
                return nil
            }
        }

        guard let finalProgram = program else { return nil }
        do {
            let instance = try FluxRuntime.instantiate(program: finalProgram)
            lock.withLock {
                runtimeInstances[installId] = instance
                lastErrors.removeValue(forKey: installId)
            }
            return instance
        } catch {
            recordRuntimeError(error.localizedDescription, for: installId)
            return nil
        }
    }

    // MARK: - Atomic Install / Update / Uninstall

    @discardableResult
    public func installFromZipData(
        _ zipData: Data,
        sourceKind: HotThemeSourceKind = .zip,
        sourceURL: String? = nil,
        ownerSlug: String? = nil,
        subpath: String? = nil,
        sourceRef: String? = nil,
        commitSha: String? = nil,
        overrideInstallId: String? = nil,
        allowReservedIdsForTesting: Bool = false
    ) throws -> InstalledHotTheme {
        let files = try SafeZipExtractor.extractFiles(from: zipData)
        return try installFromFileMap(
            files,
            sourceKind: sourceKind,
            sourceURL: sourceURL,
            ownerSlug: ownerSlug,
            subpath: subpath,
            sourceRef: sourceRef,
            commitSha: commitSha,
            overrideInstallId: overrideInstallId,
            allowReservedIdsForTesting: allowReservedIdsForTesting
        )
    }

    @discardableResult
    public func installFromDirectory(
        _ directoryURL: URL,
        sourceKind: HotThemeSourceKind = .directory,
        sourceURL: String? = nil,
        ownerSlug: String? = "local",
        subpath: String? = nil,
        overrideInstallId: String? = nil,
        allowReservedIdsForTesting: Bool = false
    ) throws -> InstalledHotTheme {
        let files = try readFileMap(fromDirectory: directoryURL)
        return try installFromFileMap(
            files,
            sourceKind: sourceKind,
            sourceURL: sourceURL ?? directoryURL.path,
            ownerSlug: ownerSlug,
            subpath: subpath,
            overrideInstallId: overrideInstallId,
            allowReservedIdsForTesting: allowReservedIdsForTesting
        )
    }

    @discardableResult
    public func installFromFileMap(
        _ files: [String: Data],
        sourceKind: HotThemeSourceKind,
        sourceURL: String? = nil,
        ownerSlug: String? = nil,
        subpath: String? = nil,
        originSubpath: String? = nil,
        sourceRef: String? = nil,
        commitSha: String? = nil,
        overrideInstallId: String? = nil,
        allowReservedIdsForTesting: Bool = false
    ) throws -> InstalledHotTheme {
        let parsed = try HotThemePackageParser.parse(
            files: files,
            subpath: subpath,
            allowReservedIdsForTesting: allowReservedIdsForTesting
        )
        return try installParsedPackage(
            parsed,
            sourceKind: sourceKind,
            sourceURL: sourceURL,
            ownerSlug: ownerSlug,
            subpath: originSubpath ?? subpath,
            sourceRef: sourceRef,
            commitSha: commitSha,
            overrideInstallId: overrideInstallId
        )
    }

    @discardableResult
    public func installParsedPackage(
        _ parsed: ParsedHotThemePackage,
        sourceKind: HotThemeSourceKind,
        sourceURL: String? = nil,
        ownerSlug: String? = nil,
        subpath: String? = nil,
        sourceRef: String? = nil,
        commitSha: String? = nil,
        overrideInstallId: String? = nil
    ) throws -> InstalledHotTheme {
        let manifest = parsed.manifest
        let installId: String
        if let ov = overrideInstallId, ov.hasPrefix(ThemeSelection.hotPrefix) {
            installId = ov
        } else {
            installId = HotThemeNaming.makeInstallId(ownerSlug: ownerSlug, shortId: manifest.id)
        }

        // 1. Compile, instantiate, and run 1 smoke dry-run frame BEFORE touching disk!
        let program = try FluxCompiler.compile(
            source: parsed.swiftSource,
            entryName: manifest.entry,
            nitroEntryName: manifest.nitroEntry
        )
        let instance = try FluxRuntime.instantiate(program: program)
        let smokeCanvas = NoOpDashCanvas()
        if let smokeErr = FluxRuntime.renderTheme(
            instance: instance,
            installId: installId,
            canvas: smokeCanvas,
            powerFX: PowerFXState(),
            reactiveFX: ReactiveThemeState(),
            snapshot: TelemetrySnapshot(speedKmh: 45.0, vehiclePowerWatts: 1200.0, vehicleBatteryPercent: 80, bleConnected: true)
        ) {
            throw smokeErr
        }

        // 2. Stage files cleanly inside reserved `.tx/staging/<txId>` without touching targetDir.
        let fm = FileManager.default
        let txId = UUID().uuidString
        let stagingDir = txStagingRootURL.appendingPathComponent(txId, isDirectory: true)
        let targetDir = themeDir(for: installId)
        let backupDir = backupDir(for: installId)
        do {
            try fm.createDirectory(at: txStagingRootURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: txBackupsRootURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try faultBeforeStagingWrite?()
            try Data(txId.utf8).write(to: stagingDir.appendingPathComponent(Self.txIdFileName), options: .atomic)
            let manifestBytes = try JSONEncoder().encode(manifest)
            try manifestBytes.write(to: stagingDir.appendingPathComponent("theme.json"), options: .atomic)
            try Data(parsed.swiftSource.utf8).write(to: stagingDir.appendingPathComponent("theme.swift"), options: .atomic)
            if let cacheBytes = try? program.encodeCacheData() {
                try cacheBytes.write(to: stagingDir.appendingPathComponent("program.fluxbc"), options: .atomic)
            }
            if let preview = parsed.previewData {
                let ext = ImageHeaderInspector.inspect(preview)?.format ?? "jpg"
                try preview.write(to: stagingDir.appendingPathComponent("preview.\(ext)"), options: .atomic)
            }
            if !parsed.assets.isEmpty {
                let assetsDir = stagingDir.appendingPathComponent("assets", isDirectory: true)
                try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
                for (spriteKey, item) in parsed.assets {
                    let ext = (item.relativePath as NSString).pathExtension.lowercased()
                    let safeExt = HotThemeQuota.allowedImageExtensions.contains(ext) ? ext : "png"
                    try item.data.write(to: assetsDir.appendingPathComponent("\(spriteKey).\(safeExt)"), options: .atomic)
                }
            }
        } catch {
            try? fm.removeItem(at: stagingDir)
            throw error
        }

        // 3. Atomically move existing targetDir into reserved `.tx/backups/<safeId>`.
        // If backup fails, abort immediately without touching targetDir.
        var movedOldToBackup = false
        if fm.fileExists(atPath: targetDir.path) {
            if fm.fileExists(atPath: backupDir.path) {
                let committedTxId = lock.withLock { installedMap[installId]?.installTxId }
                if isDirectoryCommitted(targetDir, expectedTxId: committedTxId) {
                    try fm.removeItem(at: backupDir)
                } else {
                    try? fm.removeItem(at: stagingDir)
                    throw CocoaError(.fileWriteFileExists)
                }
            }
            do {
                try faultBeforeBackupMove?()
                try fm.moveItem(at: targetDir, to: backupDir)
                movedOldToBackup = true
            } catch {
                try? fm.removeItem(at: stagingDir)
                throw error
            }
        }

        // 4. Atomically move stagingDir into targetDir. Roll back to backupDir on failure; never delete surviving backup if restore fails.
        do {
            try faultBeforeTargetMove?()
            try fm.moveItem(at: stagingDir, to: targetDir)
        } catch {
            try? fm.removeItem(at: stagingDir)
            if fm.fileExists(atPath: targetDir.path) {
                try? fm.removeItem(at: targetDir)
            }
            if movedOldToBackup && fm.fileExists(atPath: backupDir.path) {
                try? fm.moveItem(at: backupDir, to: targetDir)
            }
            throw error
        }

        let record = InstalledHotTheme(
            installId: installId,
            manifest: manifest,
            sourceKind: sourceKind,
            sourceURL: sourceURL,
            sourceSubpath: subpath,
            sourceRef: sourceRef,
            commitSha: commitSha,
            sourceSha256: program.sourceSha256,
            installedAtEpochSec: Date().timeIntervalSince1970,
            packageByteSize: parsed.totalPackageBytes,
            installTxId: txId
        )

        // 5. Commit index durably; on failure roll back in-memory state and restore backupDir -> targetDir.
        do {
            try lock.withLock {
                let prevRecord = installedMap[installId]
                let prevOrder = installedOrder
                let prevInstance = runtimeInstances[installId]
                let prevAssets = assetURLCache[installId]
                let prevError = lastErrors[installId]

                if prevRecord == nil {
                    installedOrder.append(installId)
                }
                installedMap[installId] = record
                runtimeInstances[installId] = instance
                assetURLCache.removeValue(forKey: installId)
                lastErrors.removeValue(forKey: installId)
                do {
                    try faultBeforeIndexCommit?()
                    try saveIndexLockedThrowing()
                } catch {
                    installedOrder = prevOrder
                    if let prevRecord {
                        installedMap[installId] = prevRecord
                    } else {
                        installedMap.removeValue(forKey: installId)
                    }
                    if let prevInstance {
                        runtimeInstances[installId] = prevInstance
                    } else {
                        runtimeInstances.removeValue(forKey: installId)
                    }
                    if let prevAssets {
                        assetURLCache[installId] = prevAssets
                    }
                    if let prevError {
                        lastErrors[installId] = prevError
                    }
                    throw error
                }
            }
        } catch {
            if fm.fileExists(atPath: targetDir.path) {
                try? fm.removeItem(at: targetDir)
            }
            if movedOldToBackup && fm.fileExists(atPath: backupDir.path) {
                try? fm.moveItem(at: backupDir, to: targetDir)
            }
            throw error
        }
        if movedOldToBackup && fm.fileExists(atPath: backupDir.path) {
            try? fm.removeItem(at: backupDir)
        }
        onChange?(installId)
        return record
    }

    public func uninstall(installId: String) {
        let dir = themeDir(for: installId)
        try? FileManager.default.removeItem(at: dir)
        lock.withLock {
            installedMap.removeValue(forKey: installId)
            installedOrder.removeAll { $0 == installId }
            runtimeInstances.removeValue(forKey: installId)
            assetURLCache.removeValue(forKey: installId)
            lastErrors.removeValue(forKey: installId)
            saveIndexLocked()
        }
        onChange?(installId)
    }

    // MARK: - Helpers

    private func safeDirName(for installId: String) -> String {
        installId.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
    }

    private func themeDir(for installId: String) -> URL {
        baseDirectory.appendingPathComponent(safeDirName(for: installId), isDirectory: true)
    }

    internal func backupDir(for installId: String) -> URL {
        txBackupsRootURL.appendingPathComponent(safeDirName(for: installId), isDirectory: true)
    }

    private func readDirectoryTxId(_ dir: URL) -> String? {
        let marker = dir.appendingPathComponent(Self.txIdFileName)
        guard let raw = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func isDirectoryCommitted(_ dir: URL, expectedTxId: String?) -> Bool {
        guard let expected = expectedTxId, !expected.isEmpty,
              let actual = readDirectoryTxId(dir) else {
            return false
        }
        return actual == expected
    }

    /// Recovers from interrupted theme replacements or index writes on startup.
    /// Uses explicit transaction IDs (`<themeDir>/.install_tx_id` vs `installed_index.json.installTxId`)
    /// and a reserved `.tx/` namespace so legitimate themes are never mistaken for backups and
    /// same-source asset/manifest upgrades are never falsely treated as committed before index write.
    private func recoverPendingTransactionsOnStartup() {
        let fm = FileManager.default
        // 1. Recover index if main index is missing but backup exists.
        if !fm.fileExists(atPath: indexFileURL.path), fm.fileExists(atPath: indexBackupURL.path) {
            try? fm.moveItem(at: indexBackupURL, to: indexFileURL)
        }

        // 2. Clean up orphaned staging directories inside reserved `.tx/staging/`.
        if let staged = try? fm.contentsOfDirectory(at: txStagingRootURL, includingPropertiesForKeys: nil, options: []) {
            for entry in staged {
                try? fm.removeItem(at: entry)
            }
        }

        // 3. Load committed index transaction IDs to distinguish committed vs uncommitted swaps.
        var committedTxByDirName: [String: String?] = [:]
        if let data = try? Data(contentsOf: indexFileURL),
           let list = try? JSONDecoder().decode([InstalledHotTheme].self, from: data) {
            for item in list {
                committedTxByDirName[safeDirName(for: item.installId)] = item.installTxId
            }
        }

        // 4. Recover backups inside reserved `.tx/backups/<safeId>`.
        guard let backups = try? fm.contentsOfDirectory(
            at: txBackupsRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return }

        for backupEntry in backups {
            let targetName = backupEntry.lastPathComponent
            let targetURL = baseDirectory.appendingPathComponent(targetName, isDirectory: true)
            if !fm.fileExists(atPath: targetURL.path) {
                // Process crashed after moving targetDir -> backupDir and before moving stagingDir -> targetDir.
                // Never delete backupEntry if restore fails.
                try? fm.moveItem(at: backupEntry, to: targetURL)
            } else {
                let committedTxId = committedTxByDirName[targetName] ?? nil
                if isDirectoryCommitted(targetURL, expectedTxId: committedTxId) {
                    // Transaction already committed to index; safe to remove old backup.
                    try? fm.removeItem(at: backupEntry)
                } else {
                    // Transaction did NOT commit to index; roll back uncommitted targetDir and restore backupEntry.
                    // Never delete backupEntry if restore fails.
                    if (try? fm.removeItem(at: targetURL)) != nil {
                        try? fm.moveItem(at: backupEntry, to: targetURL)
                    }
                }
            }
        }
    }

    private func loadIndexFromDisk() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let list = try? JSONDecoder().decode([InstalledHotTheme].self, from: data) else {
            return
        }
        let fm = FileManager.default
        lock.withLock {
            installedMap.removeAll()
            installedOrder.removeAll()
            for item in list {
                let swiftFile = themeDir(for: item.installId).appendingPathComponent("theme.swift")
                if fm.fileExists(atPath: swiftFile.path) {
                    installedMap[item.installId] = item
                    installedOrder.append(item.installId)
                }
            }
        }
    }

    private func saveIndexLocked() {
        try? saveIndexLockedThrowing()
    }

    private func saveIndexLockedThrowing() throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: indexFileURL.path, isDirectory: &isDir), isDir.boolValue {
            throw CocoaError(.fileWriteUnknown)
        }
        let list = installedOrder.compactMap { installedMap[$0] }
        let data = try JSONEncoder().encode(list)
        let hadIndex = fm.fileExists(atPath: indexFileURL.path)
        if hadIndex {
            if fm.fileExists(atPath: indexBackupURL.path) {
                try? fm.removeItem(at: indexBackupURL)
            }
            try? fm.copyItem(at: indexFileURL, to: indexBackupURL)
        }
        do {
            try data.write(to: indexFileURL, options: .atomic)
            if fm.fileExists(atPath: indexBackupURL.path) {
                try? fm.removeItem(at: indexBackupURL)
            }
        } catch {
            // Preserve indexBackupURL if indexFileURL is missing; never delete the only surviving backup.
            if !fm.fileExists(atPath: indexFileURL.path), fm.fileExists(atPath: indexBackupURL.path) {
                try? fm.moveItem(at: indexBackupURL, to: indexFileURL)
            }
            throw error
        }
    }

    private func readFileMap(fromDirectory rootURL: URL) throws -> [String: Data] {
        let fm = FileManager.default
        let resolvedRoot = rootURL.standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw HotThemePackageError.missingSwiftSource
        }
        var files: [String: Data] = [:]
        var totalBytes = 0
        for case let fileURL as URL in enumerator {
            let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if vals?.isSymbolicLink == true { continue }
            guard vals?.isRegularFile == true else { continue }
            let stdPath = fileURL.standardizedFileURL.path
            let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : (resolvedRoot.path + "/")
            guard stdPath.hasPrefix(rootPrefix) else { continue }
            let rel = String(stdPath.dropFirst(rootPrefix.count))
            if rel.hasPrefix(".git/") || rel.hasPrefix(".build/") { continue }
            let size = vals?.fileSize ?? 0
            if files.count >= HotThemeQuota.maxFileCount {
                throw SafeZipError.tooManyFiles(limit: HotThemeQuota.maxFileCount)
            }
            if totalBytes + size > HotThemeQuota.maxExtractedBytes {
                throw SafeZipError.extractedSizeLimitExceeded(limit: HotThemeQuota.maxExtractedBytes)
            }
            let data = try Data(contentsOf: fileURL)
            totalBytes += data.count
            files[rel] = data
        }
        return files
    }
}

/// Lightweight no-op `DashCanvas` used during installation smoke validation.
private final class NoOpDashCanvas: DashCanvas {
    var screen: DashScreenProfile = .fiveInch
    func save() {}
    func restore() {}
    func translate(dx: Double, dy: Double) {}
    func scale(sx: Double, sy: Double) {}
    func clipRect(rect: DashRect) {}
    func clipPath(path: DashPath, evenOdd: Bool) {}
    func clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
    func clipOutKeepouts() {}
    func setShadow(blur: Double, color: DashColor) {}
    func clearShadow() {}
    func fillRect(rect: DashRect, color: DashColor) {}
    func fillPath(path: DashPath, color: DashColor) {}
    func strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: [Double]?) {}
    func fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
    func drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {}
    func drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {}
    func drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    func drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    func drawGlassCard(rect: DashRect) {}
    func fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: [DashColor], locations: [Double]?) {}
    func drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
    func drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: [DashColor], locations: [Double]) {}
    func drawText(text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor, align: DashTextAlign, monoDigits: Bool, glowColor: DashColor?, skew: Double, kern: Double, strokeColor: DashColor?, strokeWidthPercent: Double) {}
    func drawGradientText(text: String, x: Double, y: Double, size: Double, colors: [DashColor], glowColor: DashColor, skew: Double, align: DashTextAlign, kern: Double, horizontal: Bool) {}
    func drawImage(name: String, cx: Double, cy: Double, width: Double, height: Double, anchorX: Double, anchorY: Double, rotationDeg: Double, scaleX: Double, scaleY: Double, alpha: Double, additive: Bool) {}
}
