// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import zlib

/// Metadata snapshot embedded into `manifest.json` inside exported ZIP bundles and readable reports.
public struct CustomDiagnosticManifestContext: Sendable {
    public var appVersion: String
    public var buildNumber: String
    public var deviceModel: String
    public var osVersion: String
    public var activeDraftCount: Int
    public var pendingRetryCount: Int
    public var tombstoneCount: Int
    public var featureFlags: [String: String]

    public init(
        appVersion: String = "unknown",
        buildNumber: String = "0",
        deviceModel: String = "Apple",
        osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
        activeDraftCount: Int = 0,
        pendingRetryCount: Int = 0,
        tombstoneCount: Int = 0,
        featureFlags: [String: String] = [:]
    ) {
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.activeDraftCount = activeDraftCount
        self.pendingRetryCount = pendingRetryCount
        self.tombstoneCount = tombstoneCount
        self.featureFlags = featureFlags
    }
}

/// Dual-channel exporter for custom diagnostic logs:
/// 1. Standard deflated ZIP bundle (`manifest.json` + `custom-diag.jsonl` + optional `upstream-recent.txt`).
/// 2. Compact human-readable plain-text report (`.txt` file + in-memory string for clipboard copy).
public enum CustomDiagnosticBundleExporter {
    public static let exportSubdirectoryName = "CustomDiagnosticsExport"

    public static func exportDirectoryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(exportSubdirectoryName, isDirectory: true)
    }

    /// Removes stale temporary exports before generating a fresh bundle or text file.
    public static func cleanExportDirectory() {
        let fm = FileManager.default
        let dir = exportDirectoryURL()
        if fm.fileExists(atPath: dir.path) {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for item in items {
                    try? fm.removeItem(at: item)
                }
            }
        } else {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Builds `manifest.json` bytes with non-sensitive system, storage, and coordinator diagnostics.
    public static func buildManifestData(
        store: CustomDiagnosticLogStore,
        context: CustomDiagnosticManifestContext,
        redacted: Bool,
        exportedAt: Date = Date()
    ) throws -> Data {
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let freeDiskBytes: Int64 = {
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: store.directoryURL.path),
               let free = attrs[.systemFreeSize] as? NSNumber {
                return free.int64Value
            }
            return -1
        }()

        let safeFlags: [String: String] = Dictionary(uniqueKeysWithValues: context.featureFlags.map { k, v in
            (k, redacted ? CustomDiagnosticSanitizer.redactKeyValue(key: k, value: v) : v)
        })

        let payload: [String: Any] = [
            "schemaVersion": CustomDiagnosticConstants.schemaVersion,
            "exportedAt": df.string(from: exportedAt),
            "redacted": redacted,
            "bootId": store.bootId,
            "minLevel": store.minLevel.rawValue,
            "appVersion": context.appVersion,
            "buildNumber": context.buildNumber,
            "deviceModel": context.deviceModel,
            "osVersion": context.osVersion,
            "freeDiskBytes": freeDiskBytes,
            "diagDiskUsageBytes": store.diskUsageBytes(),
            "droppedDebugCount": store.droppedDebugCount,
            "droppedNonDebugCount": store.droppedNonDebugCount,
            "tripDraftCoordinator": [
                "activeDraftCount": context.activeDraftCount,
                "pendingRetryCount": context.pendingRetryCount,
                "tombstoneCount": context.tombstoneCount,
            ],
            "featureFlags": safeFlags,
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    /// Exports a complete ZIP diagnostic bundle (`NinebotDash-CustomDiag-<yyyyMMdd-HHmmss>.zip`).
    public static func exportZipBundle(
        store: CustomDiagnosticLogStore = .shared,
        context: CustomDiagnosticManifestContext = CustomDiagnosticManifestContext(),
        upstreamLogStore: DiagnosticLogStore? = nil,
        upstreamMetadata: [(String, String)] = [],
        redacted: Bool? = nil,
        exportedAt: Date = Date()
    ) throws -> URL {
        cleanExportDirectory()
        let shouldRedact = redacted ?? store.isRedactionEnabled

        let manifestData = try buildManifestData(
            store: store,
            context: context,
            redacted: shouldRedact,
            exportedAt: exportedAt
        )

        let jsonLines = store.collectAllJSONLines(redacted: shouldRedact)
        let jsonlText = jsonLines.isEmpty ? "" : (jsonLines.joined(separator: "\n") + "\n")
        let jsonlData = Data(jsonlText.utf8)

        var entries: [(name: String, data: Data)] = [
            ("manifest.json", manifestData),
            ("custom-diag.jsonl", jsonlData),
        ]

        if let upstream = upstreamLogStore {
            let rawUpstream = upstream.buildExportText(metadata: upstreamMetadata, redacted: shouldRedact)
            let upstreamText = shouldRedact ? CustomDiagnosticSanitizer.redact(rawUpstream) : rawUpstream
            entries.append(("upstream-recent.txt", Data(upstreamText.utf8)))
        }

        let zipData = try buildStandardZip(entries: entries)

        let ftf = DateFormatter()
        ftf.locale = Locale(identifier: "en_US_POSIX")
        ftf.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = ftf.string(from: exportedAt)
        let outURL = exportDirectoryURL().appendingPathComponent("NinebotDash-CustomDiag-\(stamp).zip")
        try zipData.write(to: outURL, options: .atomic)
        return outURL
    }

    /// Builds a compact, human-readable plain-text diagnostic report for clipboard copy or text sharing.
    public static func buildReadableText(
        store: CustomDiagnosticLogStore = .shared,
        context: CustomDiagnosticManifestContext = CustomDiagnosticManifestContext(),
        redacted: Bool? = nil,
        maxLines: Int = 500,
        exportedAt: Date = Date()
    ) -> String {
        let shouldRedact = redacted ?? store.isRedactionEnabled
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss Z"

        let events = store.recentEvents(limit: maxLines, redacted: shouldRedact)
        let diskKB = Double(store.diskUsageBytes()) / 1024.0

        var out: [String] = []
        out.append("============== NinebotDash 定制模块诊断日志 ==============")
        out.append("导出时间: \(df.string(from: exportedAt))")
        out.append("版本: \(context.appVersion) (Build \(context.buildNumber)) | 机型: \(context.deviceModel)")
        out.append("隐私脱敏: \(shouldRedact ? "已开启" : "未开启（含原始敏感信息）") | 日志级别: \(store.minLevel.rawValue)")
        out.append(String(format: "磁盘占用: %.1f KB | 丢弃DEBUG: %lld | 草稿:%d 待重试:%d 墓碑:%d",
                          diskKB, store.droppedDebugCount,
                          context.activeDraftCount, context.pendingRetryCount, context.tombstoneCount))
        out.append("记录条数: \(events.count)")
        out.append("==========================================================")
        out.append("")
        for ev in events {
            out.append(ev.formattedReadableLine(redacted: false))
        }
        out.append("")
        return out.joined(separator: "\n")
    }

    /// Writes the readable plain-text report to a temporary `.txt` file.
    public static func exportReadableTextFile(
        store: CustomDiagnosticLogStore = .shared,
        context: CustomDiagnosticManifestContext = CustomDiagnosticManifestContext(),
        redacted: Bool? = nil,
        maxLines: Int = 500,
        exportedAt: Date = Date()
    ) throws -> URL {
        cleanExportDirectory()
        let ftf = DateFormatter()
        ftf.locale = Locale(identifier: "en_US_POSIX")
        ftf.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = ftf.string(from: exportedAt)
        let outURL = exportDirectoryURL().appendingPathComponent("NinebotDash-CustomDiag-\(stamp).txt")
        let text = buildReadableText(
            store: store,
            context: context,
            redacted: redacted,
            maxLines: maxLines,
            exportedAt: exportedAt
        )
        try text.write(to: outURL, atomically: true, encoding: .utf8)
        return outURL
    }

    // MARK: - Minimal Dependency-Free Standard ZIP Writer (Deflate via zlib)

    private static func buildStandardZip(entries: [(name: String, data: Data)]) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let rawData = entry.data
            let crc = computeCRC32(rawData)
            let compressedData = rawDeflate(rawData)
            let useDeflate = compressedData != nil && (compressedData!.count < rawData.count)
            let payload = useDeflate ? compressedData! : rawData
            let method: UInt16 = useDeflate ? 8 : 0

            let localHeaderOffset = UInt32(archive.count)

            // Local file header (30 bytes + filename)
            archive.appendUInt32LE(0x04034b50)
            archive.appendUInt16LE(20) // version needed: 2.0
            archive.appendUInt16LE(0x0800) // UTF-8 filename flag
            archive.appendUInt16LE(method)
            archive.appendUInt16LE(0) // mod time
            archive.appendUInt16LE(0) // mod date
            archive.appendUInt32LE(crc)
            archive.appendUInt32LE(UInt32(payload.count))
            archive.appendUInt32LE(UInt32(rawData.count))
            archive.appendUInt16LE(UInt16(nameData.count))
            archive.appendUInt16LE(0) // extra length
            archive.append(nameData)
            archive.append(payload)

            // Central directory header (46 bytes + filename)
            centralDirectory.appendUInt32LE(0x02014b50)
            centralDirectory.appendUInt16LE(20) // version made by
            centralDirectory.appendUInt16LE(20) // version needed
            centralDirectory.appendUInt16LE(0x0800) // UTF-8 flag
            centralDirectory.appendUInt16LE(method)
            centralDirectory.appendUInt16LE(0) // mod time
            centralDirectory.appendUInt16LE(0) // mod date
            centralDirectory.appendUInt32LE(crc)
            centralDirectory.appendUInt32LE(UInt32(payload.count))
            centralDirectory.appendUInt32LE(UInt32(rawData.count))
            centralDirectory.appendUInt16LE(UInt16(nameData.count))
            centralDirectory.appendUInt16LE(0) // extra length
            centralDirectory.appendUInt16LE(0) // comment length
            centralDirectory.appendUInt16LE(0) // disk number start
            centralDirectory.appendUInt16LE(0) // internal attrs
            centralDirectory.appendUInt32LE(0) // external attrs
            centralDirectory.appendUInt32LE(localHeaderOffset)
            centralDirectory.append(nameData)
        }

        let centralDirOffset = UInt32(archive.count)
        let centralDirSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory record (22 bytes)
        archive.appendUInt32LE(0x06054b50)
        archive.appendUInt16LE(0) // disk number
        archive.appendUInt16LE(0) // disk with central dir
        archive.appendUInt16LE(UInt16(entries.count))
        archive.appendUInt16LE(UInt16(entries.count))
        archive.appendUInt32LE(centralDirSize)
        archive.appendUInt32LE(centralDirOffset)
        archive.appendUInt16LE(0) // comment length

        return archive
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        guard !data.isEmpty else { return 0 }
        return data.withUnsafeBytes { rawBuf -> UInt32 in
            guard let ptr = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            let val = zlib.crc32(0, ptr, uInt(data.count))
            return UInt32(truncatingIfNeeded: val)
        }
    }

    private static func rawDeflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = data.withUnsafeBytes { rawBuf in
            guard let srcPtr = rawBuf.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer(mutating: srcPtr)
            stream.avail_in = uInt(data.count)

            var ret: Int32 = Z_OK
            repeat {
                let written: Int = buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    ret = deflate(&stream, Z_FINISH)
                    return chunkSize - Int(stream.avail_out)
                }
                if written > 0 {
                    output.append(contentsOf: buffer[0..<written])
                }
            } while ret == Z_OK
            return ret
        }
        return status == Z_STREAM_END ? output : nil
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
