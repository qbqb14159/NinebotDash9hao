// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import CryptoKit
import Foundation

// MARK: - Level & Module

/// Log severity level for the custom diagnostic system (aligned 1:1 with Android).
public enum CustomDiagLevel: String, Codable, CaseIterable, Comparable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    public var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warn: return 2
        case .error: return 3
        }
    }

    public static func < (lhs: CustomDiagLevel, rhs: CustomDiagLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Custom domain modules tracked by the diagnostic system.
public enum CustomDiagModule: String, Codable, CaseIterable, Sendable, Identifiable {
    case sched = "SCHED"
    case gps = "GPS"
    case rideHub = "RIDE_HUB"
    case tripIO = "TRIP_IO"
    case cloudSync = "CLOUD_SYNC"
    case bleKey = "BLE_KEY"
    case yybms = "YYBMS"
    case guardHUD = "GUARD_HUD"
    case castBoot = "CAST_BOOT"
    case navTile = "NAV_TILE"
    case themeExt = "THEME_EXT"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sched: return "调度"
        case .gps: return "定位与速度"
        case .rideHub: return "骑行中枢"
        case .tripIO: return "轨迹存储"
        case .cloudSync: return "云同步"
        case .bleKey: return "蓝牙密钥"
        case .yybms: return "研阳BMS"
        case .guardHUD: return "安全守护"
        case .castBoot: return "投屏启动"
        case .navTile: return "导航瓦片"
        case .themeExt: return "主题扩展"
        }
    }
}

// MARK: - Privacy Sanitizer

/// Double-layer privacy sanitizer for custom diagnostic logs:
/// 1. Delegates to upstream read-only `DiagnosticLogSanitizer.redact(_:)`.
/// 2. Masks local sandbox user segments, container UUIDs, and iCloud Bookmark path segments.
/// 3. Fingerprints hardware/battery device IDs into irreversible 6-hex tokens (`dev#<6hex>`).
public enum CustomDiagnosticSanitizer {
    private static let macUserPathRegex = try! NSRegularExpression(
        pattern: #"/Users/([^/\s"']+)"#
    )
    private static let iosContainerPathRegex = try! NSRegularExpression(
        pattern: #"(/var/mobile/Containers/(?:Data/Application|Shared/AppGroup)/)([^/\s"']+)"#
    )
    private static let icloudMobileDocsRegex = try! NSRegularExpression(
        pattern: #"(Mobile Documents/)([^/\s"']+)(/[^/\s"']+)*"#
    )
    private static let safContentUriRegex = try! NSRegularExpression(
        pattern: #"content://[^\s,;"'}\]]+"#
    )
    private static let icloudBookmarkFieldRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(bookmark|icloud_path|folder_path|local_path|saf_uri|tree_uri)\s*([=:])\s*([^\s,;"'}\]]+)"#
    )
    private static let jsonSensitivePathKVRegex = try! NSRegularExpression(
        pattern: #"(?i)"(bookmark|icloud_path|folder_path|local_path|saf_uri|tree_uri)"\s*:\s*"((?:[^"\\]|\\.)*)""#
    )
    private static let jsonSensitiveSecretKVRegex = try! NSRegularExpression(
        pattern: #"(?i)"(sn|serial|mac|ip|lat|lon|lng|latitude|longitude|coord|dest|destination|address|api_key|apikey|token|secret|password|auth_key|ble_key)"\s*:\s*"((?:[^"\\]|\\.)*)""#
    )

    private static let sensitivePathKeys: Set<String> = [
        "bookmark", "icloud_path", "folder_path", "local_path", "saf_uri", "tree_uri"
    ]
    private static let sensitiveSecretKeys: Set<String> = [
        "sn", "serial", "mac", "ip", "lat", "lon", "lng", "latitude", "longitude",
        "coord", "dest", "destination", "address", "api_key", "apikey",
        "token", "secret", "password", "auth_key", "ble_key"
    ]

    /// Applies upstream redaction followed by custom sandbox/iCloud/SAF path redaction.
    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = DiagnosticLogSanitizer.redact(text)

        result = macUserPathRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "/Users/<redacted>"
        )
        result = iosContainerPathRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "$1<redacted>"
        )
        result = icloudMobileDocsRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "$1<redacted>"
        )
        result = safContentUriRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "content://<redacted_uri>"
        )
        result = icloudBookmarkFieldRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "$1$2<redacted_path>"
        )
        return result
    }

    /// Redacts a structured key-value pair by sensitive key name in addition to value-level redaction.
    public static func redactKeyValue(key: String, value: String) -> String {
        let lowerKey = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if sensitivePathKeys.contains(lowerKey) {
            return "<redacted_path>"
        }
        if sensitiveSecretKeys.contains(lowerKey) {
            return "<redacted>"
        }
        return redact(value)
    }

    /// Redacts a raw JSONL line including JSON-quoted `"sensitive_key":"value"` pairs.
    public static func redactJSONLine(_ line: String) -> String {
        guard !line.isEmpty else { return line }
        var result = redact(line)
        result = jsonSensitivePathKVRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "\"$1\":\"<redacted_path>\""
        )
        result = jsonSensitiveSecretKVRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..., in: result),
            withTemplate: "\"$1\":\"<redacted>\""
        )
        return result
    }

    /// Converts a raw hardware/battery UUID or identifier into an irreversible 6-hex fingerprint `dev#<6hex>`.
    public static func fingerprintDeviceID(_ rawID: String) -> String {
        let normalized = rawID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { return "dev#000000" }
        let digest = SHA256.hash(data: Data(normalized.utf8))
        let hex = digest.prefix(3).map { String(format: "%02x", $0) }.joined()
        return "dev#\(hex)"
    }

    /// Fingerprints a `CustomBatteryProfileTarget` without leaking any raw hardware UUID.
    public static func fingerprintTarget(_ target: CustomBatteryProfileTarget) -> String {
        switch target {
        case .onlineBMS(let uuid):
            return "online_bms:\(fingerprintDeviceID(uuid))"
        case .onlineVehicleBLE(let uuid):
            return "online_vehicle_ble:\(fingerprintDeviceID(uuid))"
        case .offlinePreferredBMS(let uuid):
            return "offline_preferred_bms:\(fingerprintDeviceID(uuid))"
        case .globalDefault:
            return "global_default"
        }
    }
}

// MARK: - Structured Event

/// Immutable structured diagnostic event serialized as deterministic single-line JSONL (`v = 1`).
public struct CustomDiagEvent: Codable, Equatable, Sendable, Identifiable {
    public let v: Int
    public let ts: String
    public let up: Int64
    public let boot: String
    public let seq: Int64
    public let lvl: CustomDiagLevel
    public let mod: CustomDiagModule
    public let evt: String
    public let sid: String?
    public let thr: String
    public let msg: String
    public let kv: [String: String]?

    public var id: String { "\(boot)-\(seq)" }

    public init(
        v: Int = 1,
        ts: String,
        up: Int64,
        boot: String,
        seq: Int64,
        lvl: CustomDiagLevel,
        mod: CustomDiagModule,
        evt: String,
        sid: String? = nil,
        thr: String,
        msg: String,
        kv: [String: String]? = nil
    ) {
        self.v = v
        self.ts = ts
        self.up = up
        self.boot = boot
        self.seq = seq
        self.lvl = lvl
        self.mod = mod
        self.evt = evt
        self.sid = (sid?.isEmpty == false) ? sid : nil
        self.thr = thr
        self.msg = msg
        self.kv = (kv?.isEmpty == false) ? kv : nil
    }

    /// Returns a privacy-redacted copy of this event.
    public func redacted() -> CustomDiagEvent {
        let safeMsg = CustomDiagnosticSanitizer.redact(msg)
        let safeSid = sid.map { CustomDiagnosticSanitizer.redact($0) }
        let safeKv: [String: String]? = kv.map { dict in
            var out: [String: String] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = CustomDiagnosticSanitizer.redactKeyValue(key: k, value: v)
            }
            return out
        }
        return CustomDiagEvent(
            v: v,
            ts: ts,
            up: up,
            boot: boot,
            seq: seq,
            lvl: lvl,
            mod: mod,
            evt: evt,
            sid: safeSid,
            thr: thr,
            msg: safeMsg,
            kv: safeKv
        )
    }

    /// Deterministic single-line JSONL encoding with fixed key order matching Android 1:1.
    public func encodeJSONLine(redacted shouldRedact: Bool = false) -> String {
        let e = shouldRedact ? self.redacted() : self
        var parts: [String] = []
        parts.reserveCapacity(12)
        parts.append("\"v\":\(e.v)")
        parts.append("\"ts\":\"\(Self.escapeJSON(e.ts))\"")
        parts.append("\"up\":\(e.up)")
        parts.append("\"boot\":\"\(Self.escapeJSON(e.boot))\"")
        parts.append("\"seq\":\(e.seq)")
        parts.append("\"lvl\":\"\(e.lvl.rawValue)\"")
        parts.append("\"mod\":\"\(e.mod.rawValue)\"")
        parts.append("\"evt\":\"\(Self.escapeJSON(e.evt))\"")
        if let sid = e.sid, !sid.isEmpty {
            parts.append("\"sid\":\"\(Self.escapeJSON(sid))\"")
        }
        parts.append("\"thr\":\"\(Self.escapeJSON(e.thr))\"")
        parts.append("\"msg\":\"\(Self.escapeJSON(e.msg))\"")
        if let kv = e.kv, !kv.isEmpty {
            let sortedKeys = kv.keys.sorted()
            let kvPairs = sortedKeys.map { k -> String in
                let val = kv[k] ?? ""
                return "\"\(Self.escapeJSON(k))\":\"\(Self.escapeJSON(val))\""
            }
            parts.append("\"kv\":{\(kvPairs.joined(separator: ","))}")
        }
        return "{\(parts.joined(separator: ","))}"
    }

    /// Compact single-line readable format for UI preview and plain-text copy/export.
    public func formattedReadableLine(redacted shouldRedact: Bool = true) -> String {
        let e = shouldRedact ? self.redacted() : self
        let shortTime: String
        if let tIdx = e.ts.firstIndex(of: "T") {
            let afterT = e.ts[e.ts.index(after: tIdx)...]
            if afterT.count >= 12 {
                shortTime = String(afterT.prefix(12))
            } else {
                shortTime = String(afterT)
            }
        } else {
            shortTime = e.ts
        }
        var line = "\(shortTime) [\(e.lvl.rawValue)] [\(e.mod.rawValue)] \(e.evt): \(e.msg)"
        if let kv = e.kv, !kv.isEmpty {
            let pairs = kv.keys.sorted().map { "\($0)=\(kv[$0] ?? "")" }.joined(separator: " ")
            line += " | \(pairs)"
        }
        return line
    }

    private static func escapeJSON(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count + 8)
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00..<0x20:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

// MARK: - Store Configuration & Constants

public enum CustomDiagnosticConstants {
    public static let schemaVersion: Int = 1
    public static let memoryRingCapacity: Int = 500
    public static let asyncQueueCapacity: Int = 256
    public static let batchFlushCount: Int = 32
    public static let batchFlushIntervalSec: TimeInterval = 3.0
    public static let segmentMaxBytes: Int = 512 * 1024 // 512 KB
    public static let segmentCount: Int = 5 // current + 1..4 = 2.5 MB total cap
    public static let debugTTLSeconds: TimeInterval = 86_400 // 24 hours
    public static let currentSegmentFilename: String = "diag-current.jsonl"
    public static let defaultFlushSyncTimeoutMs: Int = 200
}

// MARK: - CustomDiagnosticLogStore

/// Non-blocking, two-tier diagnostic log store for all custom NinebotDash9hao modules.
///
/// Architecture guarantees:
/// - **Zero hot-path blocking**: `log(...)` acquires a short `NSLock` only to append to the 500-event
///   memory ring and bounded 256-item write queue; disk I/O runs strictly on a dedicated serial queue.
/// - **Bounded backpressure**: When the pending write queue reaches 256 items, `DEBUG` events are
///   dropped first and counted in `droppedDebugCount` without blocking the caller.
/// - **5 × 512 KB rotating ring on disk**: Stored in `Library/Application Support/CustomDiagnostics/`
///   with `isExcludedFromBackup = true`.
/// - **24-hour DEBUG TTL**: Manual `DEBUG` mode automatically reverts to `INFO` after 86,400 seconds
///   and logs a `debug_ttl_expired` event.
public final class CustomDiagnosticLogStore: @unchecked Sendable {
    public static let shared = CustomDiagnosticLogStore()

    private static let defaultsKeyLevel = "custom_diag_min_level_v1"
    private static let defaultsKeyDebugEnabledAt = "custom_diag_debug_enabled_at_v1"

    private let stateLock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.ninebotdash.custom.diag.io", qos: .utility)

    public let directoryURL: URL
    public let bootId: String
    public let segmentMaxBytes: Int
    public let maxSegmentCount: Int
    public let memoryRingCapacity: Int
    public let pendingQueueCapacity: Int
    public let batchFlushCount: Int
    public let batchFlushIntervalSec: TimeInterval
    public let debugTTLSeconds: TimeInterval

    private let nowProvider: () -> Date
    private let uptimeProvider: () -> TimeInterval
    private let userDefaults: UserDefaults?
    private let isoFormatter: DateFormatter

    // State protected by `stateLock`
    private var _minLevel: CustomDiagLevel = .info
    private var _debugEnabledAtEpochSec: TimeInterval? = nil
    private var _isRedactionEnabled: Bool = true
    private var _seq: Int64 = 0
    private var _droppedDebugCount: Int64 = 0
    private var _droppedNonDebugCount: Int64 = 0
    private var _memoryRing: [CustomDiagEvent] = []
    private var _pendingDiskEvents: [CustomDiagEvent] = []
    private var _flushScheduled: Bool = false
    private var _activeSessionId: String? = nil
    private var _currentSessionIdProvider: (() -> String?)? = nil

    public init(
        directoryURL: URL? = nil,
        userDefaults: UserDefaults? = .standard,
        segmentMaxBytes: Int = CustomDiagnosticConstants.segmentMaxBytes,
        maxSegmentCount: Int = CustomDiagnosticConstants.segmentCount,
        memoryRingCapacity: Int = CustomDiagnosticConstants.memoryRingCapacity,
        pendingQueueCapacity: Int = CustomDiagnosticConstants.asyncQueueCapacity,
        batchFlushCount: Int = CustomDiagnosticConstants.batchFlushCount,
        batchFlushIntervalSec: TimeInterval = CustomDiagnosticConstants.batchFlushIntervalSec,
        debugTTLSeconds: TimeInterval = CustomDiagnosticConstants.debugTTLSeconds,
        bootId: String? = nil,
        nowProvider: @escaping () -> Date = { Date() },
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.directoryURL = directoryURL ?? Self.defaultDiagnosticsDirectory()
        self.userDefaults = userDefaults
        self.segmentMaxBytes = max(1024, segmentMaxBytes)
        self.maxSegmentCount = max(2, maxSegmentCount)
        self.memoryRingCapacity = max(16, memoryRingCapacity)
        self.pendingQueueCapacity = max(8, pendingQueueCapacity)
        self.batchFlushCount = max(1, batchFlushCount)
        self.batchFlushIntervalSec = max(0.05, batchFlushIntervalSec)
        self.debugTTLSeconds = max(1.0, debugTTLSeconds)
        self.bootId = bootId ?? String(format: "%08x", UInt32.random(in: 0...UInt32.max))
        self.nowProvider = nowProvider
        self.uptimeProvider = uptimeProvider

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXX"
        self.isoFormatter = df

        // Restore persisted level & check 24h DEBUG TTL on cold start
        if let ud = userDefaults,
           let raw = ud.string(forKey: Self.defaultsKeyLevel),
           let restored = CustomDiagLevel(rawValue: raw) {
            self._minLevel = restored
            if restored == .debug {
                let savedAt = ud.double(forKey: Self.defaultsKeyDebugEnabledAt)
                self._debugEnabledAtEpochSec = savedAt > 0 ? savedAt : nowProvider().timeIntervalSince1970
            }
        }

        ensureDirectoryExcludedFromBackup()
        _ = checkAndExpireDebugTTLIfNeeded()
    }

    public static func defaultDiagnosticsDirectory() -> URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return appSupport.appendingPathComponent("CustomDiagnostics", isDirectory: true)
    }

    // MARK: - Public Configuration Properties

    public var isRedactionEnabled: Bool {
        get { stateLock.withLock { _isRedactionEnabled } }
        set { stateLock.withLock { _isRedactionEnabled = newValue } }
    }

    public var minLevel: CustomDiagLevel {
        get {
            _ = checkAndExpireDebugTTLIfNeeded()
            return stateLock.withLock { _minLevel }
        }
        set {
            setMinLevel(newValue)
        }
    }

    public var debugEnabledAtEpochSec: TimeInterval? {
        stateLock.withLock { _debugEnabledAtEpochSec }
    }

    public var droppedDebugCount: Int64 {
        stateLock.withLock { _droppedDebugCount }
    }

    public var droppedNonDebugCount: Int64 {
        stateLock.withLock { _droppedNonDebugCount }
    }

    /// Pushes the active ride session ID into leaf-locked cache (preferred; zero lock inversion).
    public func setActiveSessionId(_ sessionId: String?) {
        let normalized = (sessionId?.isEmpty == false) ? sessionId : nil
        stateLock.withLock { _activeSessionId = normalized }
    }

    public func setCurrentSessionIdProvider(_ provider: (() -> String?)?) {
        stateLock.withLock { _currentSessionIdProvider = provider }
    }

    /// Updates minimum log level; enabling `DEBUG` starts the 24-hour auto-revert TTL.
    public func setMinLevel(_ level: CustomDiagLevel) {
        let nowSec = nowProvider().timeIntervalSince1970
        let changed: (old: CustomDiagLevel, new: CustomDiagLevel)? = stateLock.withLock {
            let old = _minLevel
            _minLevel = level
            if level == .debug {
                _debugEnabledAtEpochSec = nowSec
                userDefaults?.set(nowSec, forKey: Self.defaultsKeyDebugEnabledAt)
            } else {
                _debugEnabledAtEpochSec = nil
                userDefaults?.removeObject(forKey: Self.defaultsKeyDebugEnabledAt)
            }
            userDefaults?.set(level.rawValue, forKey: Self.defaultsKeyLevel)
            return old != level ? (old, level) : nil
        }
        if let changed {
            log(
                level: .info,
                module: .sched,
                event: "diag_level_changed",
                message: "诊断日志级别切换 \(changed.old.rawValue) -> \(changed.new.rawValue)",
                kv: [
                    "from": changed.old.rawValue,
                    "to": changed.new.rawValue,
                    "ttl_sec": changed.new == .debug ? "\(Int(debugTTLSeconds))" : "0",
                ]
            )
        }
    }

    /// Checks whether `DEBUG` mode has exceeded its 24-hour TTL; if so, reverts to `INFO`
    /// and emits a `debug_ttl_expired` event. Returns `true` if expired.
    @discardableResult
    public func checkAndExpireDebugTTLIfNeeded() -> Bool {
        let nowSec = nowProvider().timeIntervalSince1970
        let expiredElapsed: TimeInterval? = stateLock.withLock {
            guard _minLevel == .debug else { return nil }
            let enabledAt = _debugEnabledAtEpochSec ?? nowSec
            let elapsed = nowSec - enabledAt
            guard elapsed >= debugTTLSeconds else { return nil }
            _minLevel = .info
            _debugEnabledAtEpochSec = nil
            userDefaults?.set(CustomDiagLevel.info.rawValue, forKey: Self.defaultsKeyLevel)
            userDefaults?.removeObject(forKey: Self.defaultsKeyDebugEnabledAt)
            return elapsed
        }
        if let elapsed = expiredElapsed {
            log(
                level: .info,
                module: .sched,
                event: "debug_ttl_expired",
                message: "详细 DEBUG 模式已满 24 小时自动降回 INFO",
                kv: ["elapsed_sec": "\(Int(elapsed.rounded()))", "ttl_sec": "\(Int(debugTTLSeconds))"]
            )
            return true
        }
        return false
    }

    // MARK: - Non-Blocking Logging API

    /// Enqueues a structured diagnostic event without blocking the calling thread.
    @discardableResult
    public func log(
        level: CustomDiagLevel,
        module: CustomDiagModule,
        event: String,
        message: String,
        sessionId: String? = nil,
        kv: [String: String]? = nil
    ) -> CustomDiagEvent? {
        if level == .debug {
            _ = checkAndExpireDebugTTLIfNeeded()
        }

        let now = nowProvider()
        let upMs = Int64((uptimeProvider() * 1000.0).rounded())
        let threadShort = Self.currentThreadShortName()

        // Evaluate any external sessionId provider STRICTLY OUTSIDE `stateLock` so `stateLock`
        // remains a leaf lock (prevents AB-BA lock-order inversion and same-thread NSLock deadlock).
        let preResolvedSid: String?
        if let explicit = sessionId, !explicit.isEmpty {
            preResolvedSid = explicit
        } else {
            let provider = stateLock.withLock { _currentSessionIdProvider }
            if let provided = provider?(), !provided.isEmpty {
                preResolvedSid = provided
            } else {
                preResolvedSid = nil
            }
        }

        var shouldImmediateFlush = false
        var shouldScheduleDelayedFlush = false

        let created: CustomDiagEvent? = stateLock.withLock {
            guard level >= _minLevel else { return nil }

            // Bounded queue backpressure: when full, drop DEBUG immediately without blocking
            if _pendingDiskEvents.count >= pendingQueueCapacity {
                if level == .debug {
                    _droppedDebugCount += 1
                    return nil
                } else if let firstDebugIdx = _pendingDiskEvents.firstIndex(where: { $0.lvl == .debug }) {
                    _pendingDiskEvents.remove(at: firstDebugIdx)
                    _droppedDebugCount += 1
                } else if let firstInfoIdx = _pendingDiskEvents.firstIndex(where: { $0.lvl == .info }) {
                    _pendingDiskEvents.remove(at: firstInfoIdx)
                    _droppedNonDebugCount += 1
                } else {
                    _pendingDiskEvents.removeFirst()
                    _droppedNonDebugCount += 1
                }
            }

            _seq += 1
            let resolvedSid = preResolvedSid ?? _activeSessionId
            let tsStr = isoFormatter.string(from: now)
            let item = CustomDiagEvent(
                v: CustomDiagnosticConstants.schemaVersion,
                ts: tsStr,
                up: upMs,
                boot: bootId,
                seq: _seq,
                lvl: level,
                mod: module,
                evt: event,
                sid: resolvedSid,
                thr: threadShort,
                msg: message,
                kv: kv
            )

            _memoryRing.append(item)
            if _memoryRing.count > memoryRingCapacity {
                _memoryRing.removeFirst(_memoryRing.count - memoryRingCapacity)
            }

            _pendingDiskEvents.append(item)

            if level >= .warn || _pendingDiskEvents.count >= batchFlushCount {
                shouldImmediateFlush = true
            } else if !_flushScheduled {
                _flushScheduled = true
                shouldScheduleDelayedFlush = true
            }

            return item
        }

        if shouldImmediateFlush {
            ioQueue.async { [weak self] in
                self?.drainPendingToDiskOnIOQueue()
            }
        } else if shouldScheduleDelayedFlush {
            ioQueue.asyncAfter(deadline: .now() + batchFlushIntervalSec) { [weak self] in
                self?.drainPendingToDiskOnIOQueue()
            }
        }

        return created
    }

    /// Convenience wrappers by severity.
    public func debug(_ module: CustomDiagModule, _ event: String, _ message: String, sessionId: String? = nil, kv: [String: String]? = nil) {
        _ = log(level: .debug, module: module, event: event, message: message, sessionId: sessionId, kv: kv)
    }

    public func info(_ module: CustomDiagModule, _ event: String, _ message: String, sessionId: String? = nil, kv: [String: String]? = nil) {
        _ = log(level: .info, module: module, event: event, message: message, sessionId: sessionId, kv: kv)
    }

    public func warn(_ module: CustomDiagModule, _ event: String, _ message: String, sessionId: String? = nil, kv: [String: String]? = nil) {
        _ = log(level: .warn, module: module, event: event, message: message, sessionId: sessionId, kv: kv)
    }

    public func error(_ module: CustomDiagModule, _ event: String, _ message: String, sessionId: String? = nil, kv: [String: String]? = nil) {
        _ = log(level: .error, module: module, event: event, message: message, sessionId: sessionId, kv: kv)
    }

    /// Synchronously waits up to `timeoutMs` for queued events to be written to disk
    /// (called on app backgrounding / termination). Never deadlocks even if disk is slow.
    @discardableResult
    public func flushSync(timeoutMs: Int = CustomDiagnosticConstants.defaultFlushSyncTimeoutMs) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        ioQueue.async { [weak self] in
            self?.drainPendingToDiskOnIOQueue()
            sem.signal()
        }
        let result = sem.wait(timeout: .now() + .milliseconds(max(1, timeoutMs)))
        return result == .success
    }

    // MARK: - Memory Hot-Ring Querying

    /// Returns events from the 500-item in-memory hot ring, filtered by optional module,
    /// minimum level, and case-insensitive keyword.
    public func recentEvents(
        module: CustomDiagModule? = nil,
        minLevel: CustomDiagLevel? = nil,
        keyword: String? = nil,
        limit: Int = 500,
        redacted: Bool? = nil
    ) -> [CustomDiagEvent] {
        let (snapshot, shouldRedact) = stateLock.withLock {
            (_memoryRing, redacted ?? _isRedactionEnabled)
        }
        let needle = keyword?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var filtered: [CustomDiagEvent] = []
        filtered.reserveCapacity(min(limit, snapshot.count))

        for item in snapshot {
            if let mod = module, item.mod != mod { continue }
            if let minLvl = minLevel, item.lvl < minLvl { continue }
            let resolved = shouldRedact ? item.redacted() : item
            if !needle.isEmpty {
                let hay = "\(resolved.mod.rawValue) \(resolved.evt) \(resolved.msg) \(resolved.kv?.description ?? "")".lowercased()
                if !hay.contains(needle) { continue }
            }
            filtered.append(resolved)
        }
        if filtered.count > limit {
            return Array(filtered.suffix(limit))
        }
        return filtered
    }

    // MARK: - Disk Ring Reading, Usage & Clearing

    /// Returns total disk bytes occupied by all rotating diagnostic segments (`diag-*.jsonl`).
    public func diskUsageBytes() -> Int64 {
        ioQueue.sync {
            let fm = FileManager.default
            var total: Int64 = 0
            for url in allSegmentURLsChronological() {
                if let attrs = try? fm.attributesOfItem(atPath: url.path),
                   let size = attrs[.size] as? NSNumber {
                    total += size.int64Value
                }
            }
            return total
        }
    }

    /// Reads all persisted segments in chronological order (`diag-4..1` -> `diag-current`)
    /// plus any unflushed pending events, returning sanitized or raw JSONL lines.
    public func collectAllJSONLines(redacted: Bool? = nil) -> [String] {
        _ = flushSync(timeoutMs: 500)
        let shouldRedact = stateLock.withLock { redacted ?? _isRedactionEnabled }
        let diskLines: [String] = ioQueue.sync {
            var lines: [String] = []
            for url in allSegmentURLsChronological() {
                guard let content = try? String(contentsOf: url, encoding: .utf8) else { continue }
                for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
                    let lineStr = String(rawLine)
                    lines.append(shouldRedact ? CustomDiagnosticSanitizer.redactJSONLine(lineStr) : lineStr)
                }
            }
            return lines
        }
        let remainingPending: [String] = stateLock.withLock {
            _pendingDiskEvents.map { $0.encodeJSONLine(redacted: shouldRedact) }
        }
        return diskLines + remainingPending
    }

    /// Clears the in-memory ring, pending write buffer, and all rotating disk segments.
    public func clearAll() {
        stateLock.withLock {
            _memoryRing.removeAll(keepingCapacity: false)
            _pendingDiskEvents.removeAll(keepingCapacity: false)
            _flushScheduled = false
        }
        ioQueue.sync {
            let fm = FileManager.default
            for url in allSegmentURLsChronological() {
                try? fm.removeItem(at: url)
            }
        }
    }

    // MARK: - Private Disk I/O Helpers (ioQueue only)

    private func ensureDirectoryExcludedFromBackup() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        var url = directoryURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private func allSegmentURLsChronological() -> [URL] {
        var urls: [URL] = []
        let rotatedCount = max(0, maxSegmentCount - 1)
        if rotatedCount > 0 {
            for idx in stride(from: rotatedCount, through: 1, by: -1) {
                urls.append(directoryURL.appendingPathComponent("diag-\(idx).jsonl"))
            }
        }
        urls.append(directoryURL.appendingPathComponent(CustomDiagnosticConstants.currentSegmentFilename))
        return urls
    }

    private func drainPendingToDiskOnIOQueue() {
        let batch: [CustomDiagEvent] = stateLock.withLock {
            _flushScheduled = false
            guard !_pendingDiskEvents.isEmpty else { return [] }
            let items = _pendingDiskEvents
            _pendingDiskEvents.removeAll(keepingCapacity: true)
            return items
        }
        guard !batch.isEmpty else { return }

        ensureDirectoryExcludedFromBackup()

        let currentURL = directoryURL.appendingPathComponent(CustomDiagnosticConstants.currentSegmentFilename)
        let fm = FileManager.default

        for event in batch {
            // Store raw on disk so user can toggle redaction dynamically during export/view;
            // export & UI default to redacted = true.
            let line = event.encodeJSONLine(redacted: false) + "\n"
            guard let data = line.data(using: .utf8) else { continue }

            let currentSize = fileSizeBytes(at: currentURL)
            if currentSize > 0 && currentSize + data.count > segmentMaxBytes {
                rotateSegmentsOnIOQueue()
            }

            if !fm.fileExists(atPath: currentURL.path) {
                fm.createFile(atPath: currentURL.path, contents: data)
            } else if let handle = try? FileHandle(forWritingTo: currentURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        }
    }

    private func rotateSegmentsOnIOQueue() {
        let fm = FileManager.default
        let rotatedCount = max(1, maxSegmentCount - 1)

        // Remove oldest segment (e.g., diag-4.jsonl)
        let oldest = directoryURL.appendingPathComponent("diag-\(rotatedCount).jsonl")
        if fm.fileExists(atPath: oldest.path) {
            try? fm.removeItem(at: oldest)
        }

        // Shift diag-(n-1) -> diag-n (remove existing destination first so FileManager.moveItem never fails on residual files)
        if rotatedCount >= 2 {
            for idx in stride(from: rotatedCount - 1, through: 1, by: -1) {
                let src = directoryURL.appendingPathComponent("diag-\(idx).jsonl")
                let dst = directoryURL.appendingPathComponent("diag-\(idx + 1).jsonl")
                if fm.fileExists(atPath: src.path) {
                    if fm.fileExists(atPath: dst.path) {
                        try? fm.removeItem(at: dst)
                    }
                    try? fm.moveItem(at: src, to: dst)
                }
            }
        }

        // Move diag-current.jsonl -> diag-1.jsonl (fallback to remove currentURL if move fails to guarantee quota cap)
        let currentURL = directoryURL.appendingPathComponent(CustomDiagnosticConstants.currentSegmentFilename)
        let firstRotated = directoryURL.appendingPathComponent("diag-1.jsonl")
        if fm.fileExists(atPath: currentURL.path) {
            if fm.fileExists(atPath: firstRotated.path) {
                try? fm.removeItem(at: firstRotated)
            }
            do {
                try fm.moveItem(at: currentURL, to: firstRotated)
            } catch {
                try? fm.removeItem(at: currentURL)
            }
        }
    }

    private func fileSizeBytes(at url: URL) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.intValue
    }

    private static func currentThreadShortName() -> String {
        if Thread.isMainThread {
            return "main"
        }
        if let name = Thread.current.name, !name.isEmpty {
            return String(name.prefix(16))
        }
        let label = String(cString: __dispatch_queue_get_label(nil))
        if !label.isEmpty {
            if let last = label.split(separator: ".").last {
                return String(last.prefix(16))
            }
            return String(label.prefix(16))
        }
        return "bg"
    }
}
