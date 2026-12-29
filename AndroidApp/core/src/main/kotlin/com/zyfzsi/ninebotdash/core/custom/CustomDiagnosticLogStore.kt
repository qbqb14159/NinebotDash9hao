// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.telemetry.DiagnosticLogSanitizer
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

// MARK: - Level & Module

/** Log severity level for the custom diagnostic system (aligned 1:1 with iOS). */
enum class CustomDiagLevel(val wireName: String, val rank: Int) {
    DEBUG("DEBUG", 0),
    INFO("INFO", 1),
    WARN("WARN", 2),
    ERROR("ERROR", 3);

    companion object {
        fun fromWireName(raw: String?): CustomDiagLevel? =
            entries.firstOrNull { it.wireName.equals(raw, ignoreCase = true) }
    }
}

/** Custom domain modules tracked by the diagnostic system (aligned with iOS). */
enum class CustomDiagModule(val wireName: String, val displayName: String) {
    SCHED("SCHED", "调度"),
    RIDE_HUB("RIDE_HUB", "骑行中枢"),
    TRIP_IO("TRIP_IO", "轨迹存储"),
    CLOUD_SYNC("CLOUD_SYNC", "云同步"),
    BLE_KEY("BLE_KEY", "蓝牙密钥"),
    YYBMS("YYBMS", "研阳BMS"),
    GUARD_HUD("GUARD_HUD", "安全守护"),
    CAST_BOOT("CAST_BOOT", "投屏启动"),
    NAV_TILE("NAV_TILE", "导航瓦片"),
    GPS("GPS", "定位与速度"),
    THEME_EXT("THEME_EXT", "主题扩展");

    companion object {
        fun fromWireName(raw: String?): CustomDiagModule? =
            entries.firstOrNull { it.wireName.equals(raw, ignoreCase = true) }
    }
}

// MARK: - Persistence Bridge (Pure JVM, Android SharedPreferences injected at runtime)

interface CustomDiagPersistence {
    fun getString(key: String): String?
    fun putString(key: String, value: String)
    fun getDouble(key: String): Double?
    fun putDouble(key: String, value: Double)
    fun remove(key: String)
}

// MARK: - Privacy Sanitizer

/**
 * Double-layer privacy sanitizer for custom diagnostic logs:
 * 1. Delegates to upstream read-only [DiagnosticLogSanitizer.redact].
 * 2. Masks macOS/iOS/Android user & sandbox paths, iCloud Mobile Documents, and SAF content:// URIs.
 * 3. Fingerprints hardware/battery device IDs into irreversible 6-hex tokens (`dev#<6hex>`).
 */
object CustomDiagnosticSanitizer {
    private val macUserPathRegex = Regex("""/Users/([^/\s"']+)""")
    private val iosContainerPathRegex = Regex(
        """(/var/mobile/Containers/(?:Data/Application|Shared/AppGroup)/)([^/\s"']+)"""
    )
    private val androidDataPathRegex = Regex(
        """(/(?:data/user/\d+|data/data|storage/emulated/\d+)/)([^/\s"']+)"""
    )
    private val icloudMobileDocsRegex = Regex(
        """(Mobile Documents/)([^/\s"']+)(/[^/\s"']+)*"""
    )
    private val safContentUriRegex = Regex(
        """content://[^\s,;"'}\]]+"""
    )
    private val pathFieldRegex = Regex(
        """(?i)\b(bookmark|icloud_path|folder_path|local_path|saf_uri|tree_uri)\s*([=:])\s*([^\s,;"'}\]]+)"""
    )
    private val jsonSensitivePathKVRegex = Regex(
        """(?i)"(bookmark|icloud_path|folder_path|local_path|saf_uri|tree_uri)"\s*:\s*"((?:[^"\\]|\\.)*)""""
    )
    private val jsonSensitiveSecretKVRegex = Regex(
        """(?i)"(sn|serial|mac|ip|lat|lon|lng|latitude|longitude|coord|dest|destination|address|api_key|apikey|token|secret|password|auth_key|ble_key)"\s*:\s*"((?:[^"\\]|\\.)*)""""
    )
    private val sensitivePathKeys = setOf(
        "bookmark", "icloud_path", "folder_path", "local_path", "saf_uri", "tree_uri"
    )
    private val sensitiveSecretKeys = setOf(
        "sn", "serial", "mac", "ip", "lat", "lon", "lng", "latitude", "longitude",
        "coord", "dest", "destination", "address", "api_key", "apikey",
        "token", "secret", "password", "auth_key", "ble_key"
    )

    fun redact(text: String): String {
        if (text.isEmpty()) return text
        var result = DiagnosticLogSanitizer.redact(text)
        result = macUserPathRegex.replace(result, "/Users/<redacted>")
        result = iosContainerPathRegex.replace(result, "$1<redacted>")
        result = androidDataPathRegex.replace(result, "$1<redacted>")
        result = icloudMobileDocsRegex.replace(result, "$1<redacted>")
        result = safContentUriRegex.replace(result, "content://<redacted_uri>")
        result = pathFieldRegex.replace(result, "$1$2<redacted_path>")
        return result
    }

    /** Redacts a structured key-value pair by sensitive key name in addition to value-level redaction. */
    fun redactKeyValue(key: String, value: String): String {
        val lowerKey = key.trim().lowercase(Locale.US)
        if (lowerKey in sensitivePathKeys) return "<redacted_path>"
        if (lowerKey in sensitiveSecretKeys) return "<redacted>"
        return redact(value)
    }

    /** Redacts a raw JSONL line including JSON-quoted `"sensitive_key":"value"` pairs. */
    fun redactJSONLine(line: String): String {
        if (line.isEmpty()) return line
        var result = redact(line)
        result = jsonSensitivePathKVRegex.replace(result, "\"$1\":\"<redacted_path>\"")
        result = jsonSensitiveSecretKVRegex.replace(result, "\"$1\":\"<redacted>\"")
        return result
    }

    /** Converts a raw hardware/battery UUID or MAC into an irreversible 6-hex fingerprint `dev#<6hex>`. */
    fun fingerprintDeviceID(rawID: String): String {
        val normalized = rawID.trim().uppercase(Locale.US)
        if (normalized.isEmpty()) return "dev#000000"
        val digest = MessageDigest.getInstance("SHA-256").digest(normalized.toByteArray(Charsets.UTF_8))
        val sb = StringBuilder(10)
        sb.append("dev#")
        for (i in 0 until 3) {
            val b = digest[i].toInt() and 0xFF
            sb.append(HEX_CHARS[b ushr 4])
            sb.append(HEX_CHARS[b and 0x0F])
        }
        return sb.toString()
    }

    fun fingerprintTarget(kind: String, rawDeviceID: String?): String {
        if (kind == "global_default" || rawDeviceID.isNullOrBlank()) return kind
        return "$kind:${fingerprintDeviceID(rawDeviceID)}"
    }

    private const val HEX_CHARS = "0123456789abcdef"
}

// MARK: - Structured Event

/** Immutable structured diagnostic event serialized as deterministic single-line JSONL (`v = 1`). */
data class CustomDiagEvent(
    val v: Int = CustomDiagnosticConstants.SCHEMA_VERSION,
    val ts: String,
    val up: Long,
    val boot: String,
    val seq: Long,
    val lvl: CustomDiagLevel,
    val mod: CustomDiagModule,
    val evt: String,
    val sid: String? = null,
    val thr: String,
    val msg: String,
    val kv: Map<String, String>? = null
) {
    val id: String get() = "$boot-$seq"

    fun redacted(): CustomDiagEvent {
        val safeMsg = CustomDiagnosticSanitizer.redact(msg)
        val safeSid = sid?.takeIf { it.isNotEmpty() }?.let { CustomDiagnosticSanitizer.redact(it) }
        val safeKv = kv?.takeIf { it.isNotEmpty() }?.entries?.associate { (k, v) ->
            k to CustomDiagnosticSanitizer.redactKeyValue(k, v)
        }
        return copy(sid = safeSid, msg = safeMsg, kv = safeKv)
    }

    /** Deterministic single-line JSONL encoding with fixed key order matching iOS 1:1. */
    fun encodeJSONLine(redacted: Boolean = false): String {
        val e = if (redacted) this.redacted() else this
        val sb = StringBuilder(192)
        sb.append("{\"v\":").append(e.v)
        sb.append(",\"ts\":\"").append(escapeJSON(e.ts)).append('"')
        sb.append(",\"up\":").append(e.up)
        sb.append(",\"boot\":\"").append(escapeJSON(e.boot)).append('"')
        sb.append(",\"seq\":").append(e.seq)
        sb.append(",\"lvl\":\"").append(e.lvl.wireName).append('"')
        sb.append(",\"mod\":\"").append(e.mod.wireName).append('"')
        sb.append(",\"evt\":\"").append(escapeJSON(e.evt)).append('"')
        val sidVal = e.sid
        if (!sidVal.isNullOrEmpty()) {
            sb.append(",\"sid\":\"").append(escapeJSON(sidVal)).append('"')
        }
        sb.append(",\"thr\":\"").append(escapeJSON(e.thr)).append('"')
        sb.append(",\"msg\":\"").append(escapeJSON(e.msg)).append('"')
        val kvMap = e.kv
        if (!kvMap.isNullOrEmpty()) {
            sb.append(",\"kv\":{")
            val sortedKeys = kvMap.keys.sorted()
            for (idx in sortedKeys.indices) {
                if (idx > 0) sb.append(',')
                val k = sortedKeys[idx]
                val vStr = kvMap[k] ?: ""
                sb.append('"').append(escapeJSON(k)).append("\":\"").append(escapeJSON(vStr)).append('"')
            }
            sb.append('}')
        }
        sb.append('}')
        return sb.toString()
    }

    /** Compact single-line readable format for UI preview and plain-text copy/export. */
    fun formattedReadableLine(redacted: Boolean = true): String {
        val e = if (redacted) this.redacted() else this
        val tIdx = e.ts.indexOf('T')
        val shortTime = if (tIdx >= 0 && tIdx + 1 < e.ts.length) {
            val afterT = e.ts.substring(tIdx + 1)
            if (afterT.length >= 12) afterT.substring(0, 12) else afterT
        } else {
            e.ts
        }
        val sb = StringBuilder(128)
        sb.append(shortTime)
            .append(" [").append(e.lvl.wireName).append("] [").append(e.mod.wireName).append("] ")
            .append(e.evt)
        if (e.msg.isNotEmpty()) {
            sb.append(": ").append(e.msg)
        }
        val kvMap = e.kv
        if (!kvMap.isNullOrEmpty()) {
            sb.append(" | ")
            val sortedKeys = kvMap.keys.sorted()
            for (idx in sortedKeys.indices) {
                if (idx > 0) sb.append(' ')
                val k = sortedKeys[idx]
                sb.append(k).append('=').append(kvMap[k] ?: "")
            }
        }
        return sb.toString()
    }

    companion object {
        fun escapeJSON(s: String): String {
            val sb = StringBuilder(s.length + 8)
            for (ch in s) {
                when (ch) {
                    '"' -> sb.append("\\\"")
                    '\\' -> sb.append("\\\\")
                    '\b' -> sb.append("\\b")
                    '\u000C' -> sb.append("\\f")
                    '\n' -> sb.append("\\n")
                    '\r' -> sb.append("\\r")
                    '\t' -> sb.append("\\t")
                    else -> {
                        if (ch.code < 0x20) {
                            sb.append(String.format(Locale.US, "\\u%04x", ch.code))
                        } else {
                            sb.append(ch)
                        }
                    }
                }
            }
            return sb.toString()
        }
    }
}

// MARK: - Store Configuration & Constants

object CustomDiagnosticConstants {
    const val SCHEMA_VERSION: Int = 1
    const val MEMORY_RING_CAPACITY: Int = 500
    const val ASYNC_QUEUE_CAPACITY: Int = 256
    const val BATCH_FLUSH_COUNT: Int = 32
    const val BATCH_FLUSH_INTERVAL_MS: Long = 3_000L
    const val SEGMENT_MAX_BYTES: Int = 512 * 1024 // 512 KB
    const val SEGMENT_COUNT: Int = 5 // current + 1..4 = 2.5 MB total cap
    const val DEBUG_TTL_SECONDS: Double = 86_400.0 // 24 hours
    const val CURRENT_SEGMENT_FILENAME: String = "diag-current.jsonl"
    const val DEFAULT_FLUSH_SYNC_TIMEOUT_MS: Long = 200L
}

// MARK: - CustomDiagnosticLogStore

/**
 * Non-blocking, two-tier diagnostic log store for all custom NinebotDash9hao modules.
 *
 * Pure JVM (zero Android SDK dependencies, R8-safe via deterministic JSON encoding).
 * - Memory hot-ring: 500 events.
 * - Bounded async queue: 256 events; drops DEBUG first on overflow without blocking callers.
 * - Disk ring: 5 × 512 KB rotating JSONL segments (`diag-current.jsonl`, `diag-1..4.jsonl`).
 * - 24h DEBUG TTL auto-revert to INFO with `debug_ttl_expired` event.
 */
class CustomDiagnosticLogStore(
    directory: File? = null,
    persistence: CustomDiagPersistence? = null,
    val segmentMaxBytes: Int = CustomDiagnosticConstants.SEGMENT_MAX_BYTES,
    val maxSegmentCount: Int = CustomDiagnosticConstants.SEGMENT_COUNT,
    val memoryRingCapacity: Int = CustomDiagnosticConstants.MEMORY_RING_CAPACITY,
    val pendingQueueCapacity: Int = CustomDiagnosticConstants.ASYNC_QUEUE_CAPACITY,
    val batchFlushCount: Int = CustomDiagnosticConstants.BATCH_FLUSH_COUNT,
    val batchFlushIntervalMs: Long = CustomDiagnosticConstants.BATCH_FLUSH_INTERVAL_MS,
    val debugTTLSeconds: Double = CustomDiagnosticConstants.DEBUG_TTL_SECONDS,
    val bootId: String = generateBootId(),
    private val nowEpochMsProvider: () -> Long = { System.currentTimeMillis() },
    private val uptimeMsProvider: () -> Long = { System.nanoTime() / 1_000_000L }
) {
    private val stateLock = Any()
    private val ioLock = Any()
    private val ioExecutor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "custom-diag-io").apply { isDaemon = true }
    }

    @Volatile
    private var _directory: File = directory ?: defaultTempDiagnosticsDirectory()

    val directory: File get() = _directory

    @Volatile
    private var _persistence: CustomDiagPersistence? = persistence

    private val isoFormatter = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSXXX", Locale.US).apply {
        timeZone = TimeZone.getDefault()
    }

    // State protected by `stateLock`
    private var _minLevel: CustomDiagLevel = CustomDiagLevel.INFO
    private var _debugEnabledAtEpochSec: Double? = null
    private var _isRedactionEnabled: Boolean = true
    private var _seq: Long = 0L
    private var _droppedDebugCount: Long = 0L
    private var _droppedNonDebugCount: Long = 0L
    private val _memoryRing = ArrayDeque<CustomDiagEvent>(memoryRingCapacity.coerceAtLeast(16))
    private val _pendingDiskEvents = ArrayDeque<CustomDiagEvent>(pendingQueueCapacity.coerceAtLeast(8))
    private var _flushScheduled: Boolean = false
    private var _activeSessionId: String? = null
    private var _currentSessionIdProvider: (() -> String?)? = null

    init {
        restorePersistedLevel()
        ensureDirectoryExists(_directory)
        checkAndExpireDebugTTLIfNeeded()
    }

    /**
     * Configures the persistent storage directory and SharedPreferences-backed persistence on
     * Android startup (e.g., `File(appContext.filesDir, "CustomDiagnostics")`).
     */
    fun configure(directory: File, persistence: CustomDiagPersistence? = null) {
        flushSync(timeoutMs = 200L)
        synchronized(ioLock) {
            _directory = directory
            ensureDirectoryExists(directory)
        }
        if (persistence != null) {
            _persistence = persistence
            restorePersistedLevel()
            checkAndExpireDebugTTLIfNeeded()
        }
    }

    private fun restorePersistedLevel() {
        val p = _persistence ?: return
        val restored = CustomDiagLevel.fromWireName(p.getString(KEY_LEVEL)) ?: return
        synchronized(stateLock) {
            _minLevel = restored
            if (restored == CustomDiagLevel.DEBUG) {
                val savedAt = p.getDouble(KEY_DEBUG_ENABLED_AT)
                _debugEnabledAtEpochSec = if (savedAt != null && savedAt > 0.0) {
                    savedAt
                } else {
                    nowEpochMsProvider() / 1000.0
                }
            } else {
                _debugEnabledAtEpochSec = null
            }
        }
    }

    // MARK: - Public Configuration Properties

    var isRedactionEnabled: Boolean
        get() = synchronized(stateLock) { _isRedactionEnabled }
        set(value) {
            synchronized(stateLock) { _isRedactionEnabled = value }
        }

    var minLevel: CustomDiagLevel
        get() {
            checkAndExpireDebugTTLIfNeeded()
            return synchronized(stateLock) { _minLevel }
        }
        @JvmName("setMinLevelProp")
        set(value) {
            setMinLevel(value)
        }

    val debugEnabledAtEpochSec: Double?
        get() = synchronized(stateLock) { _debugEnabledAtEpochSec }

    val droppedDebugCount: Long
        get() = synchronized(stateLock) { _droppedDebugCount }

    val droppedNonDebugCount: Long
        get() = synchronized(stateLock) { _droppedNonDebugCount }

    /** Pushes the active ride session ID into leaf-locked cache (preferred; zero lock inversion). */
    fun setActiveSessionId(sessionId: String?) {
        val normalized = sessionId?.takeIf { it.isNotEmpty() }
        synchronized(stateLock) { _activeSessionId = normalized }
    }

    fun setCurrentSessionIdProvider(provider: (() -> String?)?) {
        synchronized(stateLock) { _currentSessionIdProvider = provider }
    }

    fun setMinLevel(level: CustomDiagLevel) {
        val nowSec = nowEpochMsProvider() / 1000.0
        val changed: Pair<CustomDiagLevel, CustomDiagLevel>? = synchronized(stateLock) {
            val old = _minLevel
            _minLevel = level
            if (level == CustomDiagLevel.DEBUG) {
                _debugEnabledAtEpochSec = nowSec
                _persistence?.putDouble(KEY_DEBUG_ENABLED_AT, nowSec)
            } else {
                _debugEnabledAtEpochSec = null
                _persistence?.remove(KEY_DEBUG_ENABLED_AT)
            }
            _persistence?.putString(KEY_LEVEL, level.wireName)
            if (old != level) old to level else null
        }
        if (changed != null) {
            log(
                level = CustomDiagLevel.INFO,
                module = CustomDiagModule.SCHED,
                event = "diag_level_changed",
                message = "诊断日志级别切换 ${changed.first.wireName} -> ${changed.second.wireName}",
                kv = mapOf(
                    "from" to changed.first.wireName,
                    "to" to changed.second.wireName,
                    "ttl_sec" to if (changed.second == CustomDiagLevel.DEBUG) debugTTLSeconds.toInt().toString() else "0"
                )
            )
        }
    }

    /**
     * Checks whether DEBUG mode has exceeded its 24h TTL; if so, reverts to INFO and logs
     * `debug_ttl_expired`. Returns `true` if expired.
     */
    fun checkAndExpireDebugTTLIfNeeded(): Boolean {
        val nowSec = nowEpochMsProvider() / 1000.0
        val expiredElapsed: Double? = synchronized(stateLock) {
            if (_minLevel != CustomDiagLevel.DEBUG) return@synchronized null
            val enabledAt = _debugEnabledAtEpochSec ?: nowSec
            val elapsed = nowSec - enabledAt
            if (elapsed < debugTTLSeconds) return@synchronized null
            _minLevel = CustomDiagLevel.INFO
            _debugEnabledAtEpochSec = null
            _persistence?.putString(KEY_LEVEL, CustomDiagLevel.INFO.wireName)
            _persistence?.remove(KEY_DEBUG_ENABLED_AT)
            elapsed
        }
        if (expiredElapsed != null) {
            log(
                level = CustomDiagLevel.INFO,
                module = CustomDiagModule.SCHED,
                event = "debug_ttl_expired",
                message = "详细 DEBUG 模式已满 24 小时自动降回 INFO",
                kv = mapOf(
                    "elapsed_sec" to Math.round(expiredElapsed).toString(),
                    "ttl_sec" to debugTTLSeconds.toInt().toString()
                )
            )
            return true
        }
        return false
    }

    // MARK: - Non-Blocking Logging API

    fun log(
        level: CustomDiagLevel,
        module: CustomDiagModule,
        event: String,
        message: String = "",
        sessionId: String? = null,
        kv: Map<String, String>? = null
    ): CustomDiagEvent? {
        if (level == CustomDiagLevel.DEBUG) {
            checkAndExpireDebugTTLIfNeeded()
        }

        val nowMs = nowEpochMsProvider()
        val upMs = uptimeMsProvider()
        val threadShort = currentThreadShortName()

        // Evaluate any external sessionId provider STRICTLY OUTSIDE `stateLock` so `stateLock`
        // remains a leaf lock (prevents AB-BA lock-order inversion with business locks).
        val preResolvedSid: String? = if (!sessionId.isNullOrEmpty()) {
            sessionId
        } else {
            val provider = synchronized(stateLock) { _currentSessionIdProvider }
            provider?.invoke()?.takeIf { it.isNotEmpty() }
        }

        var shouldImmediateFlush = false
        var shouldScheduleDelayedFlush = false

        val created: CustomDiagEvent? = synchronized(stateLock) {
            if (level.rank < _minLevel.rank) return@synchronized null

            val cap = pendingQueueCapacity.coerceAtLeast(8)
            if (_pendingDiskEvents.size >= cap) {
                if (level == CustomDiagLevel.DEBUG) {
                    _droppedDebugCount += 1L
                    return@synchronized null
                } else {
                    val debugIdx = _pendingDiskEvents.indexOfFirst { it.lvl == CustomDiagLevel.DEBUG }
                    if (debugIdx >= 0) {
                        _pendingDiskEvents.removeAt(debugIdx)
                        _droppedDebugCount += 1L
                    } else {
                        val infoIdx = _pendingDiskEvents.indexOfFirst { it.lvl == CustomDiagLevel.INFO }
                        if (infoIdx >= 0) {
                            _pendingDiskEvents.removeAt(infoIdx)
                        } else {
                            _pendingDiskEvents.removeFirst()
                        }
                        _droppedNonDebugCount += 1L
                    }
                }
            }

            _seq += 1L
            val resolvedSid = preResolvedSid ?: _activeSessionId
            val tsStr = isoFormatter.format(Date(nowMs))
            val item = CustomDiagEvent(
                v = CustomDiagnosticConstants.SCHEMA_VERSION,
                ts = tsStr,
                up = upMs,
                boot = bootId,
                seq = _seq,
                lvl = level,
                mod = module,
                evt = event,
                sid = resolvedSid?.takeIf { it.isNotEmpty() },
                thr = threadShort,
                msg = message,
                kv = kv?.takeIf { it.isNotEmpty() }
            )

            _memoryRing.addLast(item)
            val memCap = memoryRingCapacity.coerceAtLeast(16)
            while (_memoryRing.size > memCap) {
                _memoryRing.removeFirst()
            }

            _pendingDiskEvents.addLast(item)

            if (level.rank >= CustomDiagLevel.WARN.rank || _pendingDiskEvents.size >= batchFlushCount.coerceAtLeast(1)) {
                shouldImmediateFlush = true
            } else if (!_flushScheduled) {
                _flushScheduled = true
                shouldScheduleDelayedFlush = true
            }

            item
        }

        if (shouldImmediateFlush) {
            runCatching {
                ioExecutor.execute { drainPendingToDiskOnIOThread() }
            }
        } else if (shouldScheduleDelayedFlush) {
            runCatching {
                ioExecutor.schedule(
                    { drainPendingToDiskOnIOThread() },
                    batchFlushIntervalMs.coerceAtLeast(50L),
                    TimeUnit.MILLISECONDS
                )
            }
        }

        return created
    }

    fun debug(module: CustomDiagModule, event: String, message: String = "", sessionId: String? = null, kv: Map<String, String>? = null) {
        log(CustomDiagLevel.DEBUG, module, event, message, sessionId, kv)
    }

    fun info(module: CustomDiagModule, event: String, message: String = "", sessionId: String? = null, kv: Map<String, String>? = null) {
        log(CustomDiagLevel.INFO, module, event, message, sessionId, kv)
    }

    fun warn(module: CustomDiagModule, event: String, message: String = "", sessionId: String? = null, kv: Map<String, String>? = null) {
        log(CustomDiagLevel.WARN, module, event, message, sessionId, kv)
    }

    fun error(module: CustomDiagModule, event: String, message: String = "", sessionId: String? = null, kv: Map<String, String>? = null) {
        log(CustomDiagLevel.ERROR, module, event, message, sessionId, kv)
    }

    /**
     * Synchronously waits up to [timeoutMs] for queued events to be persisted to disk.
     * Safe for lifecycle hooks (`onStop`, `onTaskRemoved`, `onDestroy`).
     */
    fun flushSync(timeoutMs: Long = CustomDiagnosticConstants.DEFAULT_FLUSH_SYNC_TIMEOUT_MS): Boolean {
        val latch = CountDownLatch(1)
        val submitted = runCatching {
            ioExecutor.execute {
                try {
                    drainPendingToDiskOnIOThread()
                } finally {
                    latch.countDown()
                }
            }
            true
        }.getOrDefault(false)
        if (!submitted) return false
        return runCatching {
            latch.await(timeoutMs.coerceAtLeast(1L), TimeUnit.MILLISECONDS)
        }.getOrDefault(false)
    }

    fun shutdown() {
        flushSync(timeoutMs = 500L)
        ioExecutor.shutdownNow()
    }

    // MARK: - Memory Hot-Ring Querying

    fun recentEvents(
        module: CustomDiagModule? = null,
        minLevel: CustomDiagLevel? = null,
        keyword: String? = null,
        limit: Int = CustomDiagnosticConstants.MEMORY_RING_CAPACITY,
        redacted: Boolean? = null
    ): List<CustomDiagEvent> {
        val (snapshot, shouldRedact) = synchronized(stateLock) {
            _memoryRing.toList() to (redacted ?: _isRedactionEnabled)
        }
        val needle = keyword?.trim()?.lowercase(Locale.US).orEmpty()
        val filtered = ArrayList<CustomDiagEvent>(minOf(limit, snapshot.size))

        for (item in snapshot) {
            if (module != null && item.mod != module) continue
            if (minLevel != null && item.lvl.rank < minLevel.rank) continue
            val resolved = if (shouldRedact) item.redacted() else item
            if (needle.isNotEmpty()) {
                val hay = "${resolved.mod.wireName} ${resolved.evt} ${resolved.msg} ${resolved.kv ?: ""}".lowercase(Locale.US)
                if (!hay.contains(needle)) continue
            }
            filtered.add(resolved)
        }
        return if (filtered.size > limit) filtered.takeLast(limit) else filtered
    }

    // MARK: - Disk Ring Reading, Usage & Clearing

    fun diskUsageBytes(): Long {
        return synchronized(ioLock) {
            var total = 0L
            for (file in allSegmentFilesChronological()) {
                if (file.exists() && file.isFile) {
                    total += file.length()
                }
            }
            total
        }
    }

    /**
     * Reads all persisted segments in chronological order (`diag-4..1` -> `diag-current`)
     * plus any unflushed pending events, returning sanitized or raw JSONL lines.
     */
    fun collectAllJSONLines(redacted: Boolean? = null): List<String> {
        flushSync(timeoutMs = 500L)
        val shouldRedact = synchronized(stateLock) { redacted ?: _isRedactionEnabled }
        val diskLines = synchronized(ioLock) {
            val lines = ArrayList<String>()
            for (file in allSegmentFilesChronological()) {
                if (!file.exists() || !file.isFile) continue
                runCatching {
                    file.forEachLine(Charsets.UTF_8) { rawLine ->
                        if (rawLine.isNotEmpty()) {
                            lines.add(if (shouldRedact) CustomDiagnosticSanitizer.redactJSONLine(rawLine) else rawLine)
                        }
                    }
                }
            }
            lines
        }
        val remainingPending = synchronized(stateLock) {
            _pendingDiskEvents.map { it.encodeJSONLine(redacted = shouldRedact) }
        }
        if (remainingPending.isEmpty()) return diskLines
        return diskLines + remainingPending
    }

    fun clearAll() {
        synchronized(stateLock) {
            _memoryRing.clear()
            _pendingDiskEvents.clear()
            _flushScheduled = false
        }
        synchronized(ioLock) {
            for (file in allSegmentFilesChronological()) {
                runCatching { if (file.exists()) file.delete() }
            }
        }
    }

    // MARK: - Private Disk I/O Helpers

    private fun ensureDirectoryExists(dir: File) {
        if (!dir.exists()) {
            runCatching { dir.mkdirs() }
        }
    }

    private fun allSegmentFilesChronological(): List<File> {
        val dir = _directory
        val files = ArrayList<File>(maxSegmentCount.coerceAtLeast(2))
        val rotatedCount = (maxSegmentCount - 1).coerceAtLeast(0)
        for (idx in rotatedCount downTo 1) {
            files.add(File(dir, "diag-$idx.jsonl"))
        }
        files.add(File(dir, CustomDiagnosticConstants.CURRENT_SEGMENT_FILENAME))
        return files
    }

    private fun drainPendingToDiskOnIOThread() {
        val batch: List<CustomDiagEvent> = synchronized(stateLock) {
            _flushScheduled = false
            if (_pendingDiskEvents.isEmpty()) return@synchronized emptyList()
            val items = _pendingDiskEvents.toList()
            _pendingDiskEvents.clear()
            items
        }
        if (batch.isEmpty()) return

        synchronized(ioLock) {
            val dir = _directory
            ensureDirectoryExists(dir)
            val currentFile = File(dir, CustomDiagnosticConstants.CURRENT_SEGMENT_FILENAME)
            val segMax = segmentMaxBytes.coerceAtLeast(1024)

            for (event in batch) {
                val lineBytes = (event.encodeJSONLine(redacted = false) + "\n").toByteArray(Charsets.UTF_8)
                val currentSize = if (currentFile.exists()) currentFile.length() else 0L
                if (currentSize > 0L && currentSize + lineBytes.size > segMax) {
                    rotateSegmentsLocked()
                }
                runCatching {
                    FileOutputStream(currentFile, true).use { fos ->
                        fos.write(lineBytes)
                    }
                }
            }
        }
    }

    private fun rotateSegmentsLocked() {
        val dir = _directory
        val rotatedCount = (maxSegmentCount - 1).coerceAtLeast(1)

        val oldest = File(dir, "diag-$rotatedCount.jsonl")
        if (oldest.exists()) {
            runCatching { oldest.delete() }
        }

        if (rotatedCount >= 2) {
            for (idx in (rotatedCount - 1) downTo 1) {
                val src = File(dir, "diag-$idx.jsonl")
                val dst = File(dir, "diag-${idx + 1}.jsonl")
                if (src.exists()) {
                    if (dst.exists()) runCatching { dst.delete() }
                    runCatching { src.renameTo(dst) }
                }
            }
        }

        val currentFile = File(dir, CustomDiagnosticConstants.CURRENT_SEGMENT_FILENAME)
        val firstRotated = File(dir, "diag-1.jsonl")
        if (currentFile.exists()) {
            if (firstRotated.exists()) runCatching { firstRotated.delete() }
            runCatching { currentFile.renameTo(firstRotated) }
        }
    }

    companion object {
        val shared: CustomDiagnosticLogStore = CustomDiagnosticLogStore()

        private const val KEY_LEVEL = "custom_diag_min_level_v1"
        private const val KEY_DEBUG_ENABLED_AT = "custom_diag_debug_enabled_at_v1"

        private fun defaultTempDiagnosticsDirectory(): File {
            val base = System.getProperty("java.io.tmpdir") ?: "/tmp"
            return File(base, "NinebotDashCustomDiagnostics")
        }

        private fun generateBootId(): String {
            val bytes = ByteArray(4)
            SecureRandom().nextBytes(bytes)
            val sb = StringBuilder(8)
            val hex = "0123456789abcdef"
            for (b in bytes) {
                val v = b.toInt() and 0xFF
                sb.append(hex[v ushr 4])
                sb.append(hex[v and 0x0F])
            }
            return sb.toString()
        }

        private fun currentThreadShortName(): String {
            val name = Thread.currentThread().name
            if (name.equals("main", ignoreCase = true)) return "main"
            if (name.isNotBlank()) {
                val tail = name.substringAfterLast('.')
                return tail.take(16)
            }
            return "bg"
        }
    }
}
