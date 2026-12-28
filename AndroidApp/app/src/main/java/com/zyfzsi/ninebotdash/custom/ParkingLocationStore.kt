// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.custom.ParkingCaptureCandidate
import com.zyfzsi.ninebotdash.core.custom.ParkingCaptureDecision
import com.zyfzsi.ninebotdash.core.custom.ParkingCaptureFixSample
import com.zyfzsi.ninebotdash.core.custom.ParkingCaptureTrigger
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationCaptureEngine
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationRecord
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationSettings
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationSource
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationStorageState
import java.io.File
import java.util.Locale
import kotlin.math.abs

enum class ParkingLocationSaveOutcome {
    SAVED,
    IGNORED_OLDER,
    IGNORED_EQUAL
}

sealed class ParkingLocationStoreError(message: String) : Exception(message) {
    data class StorageUnavailable(val state: ParkingLocationStorageState) :
        ParkingLocationStoreError("停车位置存储不可用：$state")

    data class InvalidRecord(val reason: String) :
        ParkingLocationStoreError("无效的停车位置记录：$reason")

    data class IOFailed(val detail: String) :
        ParkingLocationStoreError("停车位置持久化失败：$detail")
}

/**
 * Helper to construct a [ParkingCaptureCandidate] from an archived [RecordedTrip].
 * Strictly uses ONLY real finite `>= 0.0` `horizontalAccuracyMeters` captured from GPS fixes
 * (NEVER fabricates a default accuracy when absent).
 */
fun parkingCaptureCandidateFromRecordedTrip(
    trip: RecordedTrip,
    vehicleKey: String?,
    vehicleName: String? = null,
    capturedAt: Double = trip.summary.endedAt
): ParkingCaptureCandidate? {
    val validPoints = trip.trackPoints.filter { it.hasValidCoordinate && it.timestamp.isFinite() }
    val lastPoint = validPoints.lastOrNull() ?: return null
    val realAccuracy = lastPoint.horizontalAccuracyMeters?.takeIf { it.isFinite() && it >= 0.0 }
    val prevSample = validPoints.dropLast(1).lastOrNull()?.let { prev ->
        val prevAcc = prev.horizontalAccuracyMeters?.takeIf { it.isFinite() && it >= 0.0 }
        if (prevAcc != null) {
            ParkingCaptureFixSample(
                latitude = prev.latitude,
                longitude = prev.longitude,
                horizontalAccuracyMeters = prevAcc,
                timestamp = prev.timestamp,
                speedKmh = prev.validSpeedKmh
            )
        } else {
            null
        }
    }
    return ParkingCaptureCandidate(
        vehicleKey = ParkingLocationCaptureEngine.normalizeVehicleKey(vehicleKey),
        vehicleName = vehicleName?.trim()?.takeIf { it.isNotEmpty() },
        latitude = lastPoint.latitude,
        longitude = lastPoint.longitude,
        horizontalAccuracyMeters = realAccuracy,
        capturedAt = capturedAt,
        fixTimestamp = lastPoint.timestamp,
        tripId = trip.id,
        tripDistanceMeters = trip.summary.distanceKm * 1000.0,
        tripDurationSec = trip.summary.durationSec,
        speedKmh = lastPoint.validSpeedKmh,
        previousSample = prevSample
    )
}

/**
 * Fail-closed local JSON persistence store for per-vehicle parking locations (`parking_locations.json`).
 * 1:1 aligned with iOS `ParkingLocationStore`:
 * - Strictly local (never synced to cloud or included in `.ndtrips.json` backups).
 * - Fail-closed on read error, 0-byte file, corrupt JSON, duplicate `vehicleKey`, or invalid coordinates.
 * - Preserves newer timestamps (rejects older updates; equal timestamps preserve existing record).
 */
class ParkingLocationStore(
    val storageDir: File,
    private val fileSystem: TripFileSystem = DefaultTripFileSystem()
) {
    private val lock = Any()
    private val recordsByVehicleKey = LinkedHashMap<String, ParkingLocationRecord>()
    private var _storageState: ParkingLocationStorageState = ParkingLocationStorageState.Healthy

    val storageFile: File get() = File(storageDir, FILE_NAME)

    init {
        synchronized(lock) {
            loadFromDiskLocked()
        }
    }

    val storageState: ParkingLocationStorageState
        get() = synchronized(lock) { _storageState }

    fun reload(): ParkingLocationStorageState = synchronized(lock) {
        loadFromDiskLocked()
        _storageState
    }

    fun allRecords(): List<ParkingLocationRecord> = synchronized(lock) {
        if (!_storageState.isHealthy) return@synchronized emptyList()
        recordsByVehicleKey.values.sortedByDescending { it.parkedAt }
    }

    @Throws(ParkingLocationStoreError::class)
    fun allRecordsThrowing(): List<ParkingLocationRecord> = synchronized(lock) {
        ensureHealthyLocked()
        recordsByVehicleKey.values.sortedByDescending { it.parkedAt }
    }

    fun recordForVehicle(vehicleKey: String?): ParkingLocationRecord? = synchronized(lock) {
        if (!_storageState.isHealthy) return@synchronized null
        recordsByVehicleKey[ParkingLocationCaptureEngine.normalizeVehicleKey(vehicleKey)]
    }

    fun latestRecord(): ParkingLocationRecord? = synchronized(lock) {
        if (!_storageState.isHealthy) return@synchronized null
        recordsByVehicleKey.values.maxByOrNull { it.parkedAt }
    }

    @Throws(ParkingLocationStoreError::class)
    fun saveRecord(record: ParkingLocationRecord): ParkingLocationSaveOutcome = synchronized(lock) {
        ensureHealthyLocked()
        validateRecord(record)
        val normalizedKey = ParkingLocationCaptureEngine.normalizeVehicleKey(record.vehicleKey)
        val normalized = record.copy(
            vehicleKey = normalizedKey,
            vehicleName = record.vehicleName?.trim()?.takeIf { it.isNotEmpty() },
            note = record.note?.trim()?.takeIf { it.isNotEmpty() }
        )
        val existing = recordsByVehicleKey[normalizedKey]
        if (existing != null) {
            if (normalized.parkedAt < existing.parkedAt - TIMESTAMP_EPSILON_SEC) {
                return@synchronized ParkingLocationSaveOutcome.IGNORED_OLDER
            }
            if (abs(normalized.parkedAt - existing.parkedAt) <= TIMESTAMP_EPSILON_SEC) {
                return@synchronized ParkingLocationSaveOutcome.IGNORED_EQUAL
            }
        }
        val nextMap = LinkedHashMap(recordsByVehicleKey)
        nextMap[normalizedKey] = normalized
        persistLocked(nextMap)
        recordsByVehicleKey.clear()
        recordsByVehicleKey.putAll(nextMap)
        ParkingLocationSaveOutcome.SAVED
    }

    @Throws(ParkingLocationStoreError::class)
    fun saveManualOverride(
        vehicleKey: String?,
        vehicleName: String? = null,
        latitudeWGS84: Double,
        longitudeWGS84: Double,
        horizontalAccuracyMeters: Double = 10.0,
        parkedAt: Double = System.currentTimeMillis() / 1000.0,
        note: String? = null
    ): ParkingLocationRecord {
        val acc = if (horizontalAccuracyMeters.isFinite() && horizontalAccuracyMeters >= 0.0) {
            horizontalAccuracyMeters
        } else {
            throw ParkingLocationStoreError.InvalidRecord("水平精度非法")
        }
        val record = ParkingLocationRecord(
            vehicleKey = ParkingLocationCaptureEngine.normalizeVehicleKey(vehicleKey),
            vehicleName = vehicleName?.trim()?.takeIf { it.isNotEmpty() },
            latitudeWGS84 = latitudeWGS84,
            longitudeWGS84 = longitudeWGS84,
            horizontalAccuracyMeters = acc,
            parkedAt = parkedAt,
            source = ParkingLocationSource.MANUAL_OVERRIDE,
            isUncertain = acc > 35.0,
            sourceTripId = null,
            note = note?.trim()?.takeIf { it.isNotEmpty() }
        )
        val outcome = saveRecord(record)
        if (outcome == ParkingLocationSaveOutcome.IGNORED_OLDER || outcome == ParkingLocationSaveOutcome.IGNORED_EQUAL) {
            return recordForVehicle(record.vehicleKey) ?: record
        }
        return record
    }

    /**
     * Evaluates [candidate] via [ParkingLocationCaptureEngine] and persists it if accepted.
     * Throws [ParkingLocationStoreError] if storage is unhealthy or disk write fails.
     */
    @Throws(ParkingLocationStoreError::class)
    fun recordFromCandidate(
        trigger: ParkingCaptureTrigger,
        candidate: ParkingCaptureCandidate,
        settings: ParkingLocationSettings = ParkingLocationSettings(),
        now: Double = candidate.capturedAt
    ): Pair<ParkingCaptureDecision, ParkingLocationSaveOutcome?> {
        val decision = ParkingLocationCaptureEngine.evaluate(
            trigger = trigger,
            candidate = candidate,
            settings = settings,
            now = now
        )
        return when (decision) {
            is ParkingCaptureDecision.Rejected -> decision to null
            is ParkingCaptureDecision.Accepted -> {
                val outcome = saveRecord(decision.record)
                decision to outcome
            }
        }
    }

    @Throws(ParkingLocationStoreError::class)
    fun deleteRecord(vehicleKey: String?): Boolean = synchronized(lock) {
        ensureHealthyLocked()
        val key = ParkingLocationCaptureEngine.normalizeVehicleKey(vehicleKey)
        if (!recordsByVehicleKey.containsKey(key)) return@synchronized false
        val nextMap = LinkedHashMap(recordsByVehicleKey)
        nextMap.remove(key)
        persistLocked(nextMap)
        recordsByVehicleKey.clear()
        recordsByVehicleKey.putAll(nextMap)
        true
    }

    @Throws(ParkingLocationStoreError::class)
    fun clearAll() = synchronized(lock) {
        ensureHealthyLocked()
        if (recordsByVehicleKey.isEmpty()) return@synchronized
        val nextMap = LinkedHashMap<String, ParkingLocationRecord>()
        persistLocked(nextMap)
        recordsByVehicleKey.clear()
    }

    private fun ensureHealthyLocked() {
        if (!_storageState.isHealthy) {
            throw ParkingLocationStoreError.StorageUnavailable(_storageState)
        }
    }

    private fun validateRecord(record: ParkingLocationRecord) {
        if (!record.isValidCoordinate) {
            throw ParkingLocationStoreError.InvalidRecord("无效的经纬度坐标")
        }
        if (!record.horizontalAccuracyMeters.isFinite() || record.horizontalAccuracyMeters < 0.0) {
            throw ParkingLocationStoreError.InvalidRecord("无效的定位精度")
        }
        if (!record.parkedAt.isFinite() || record.parkedAt <= 0.0) {
            throw ParkingLocationStoreError.InvalidRecord("无效的停车时间戳")
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun loadFromDiskLocked() {
        recordsByVehicleKey.clear()
        val data = try {
            fileSystem.readData(storageFile)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                _storageState = ParkingLocationStorageState.Healthy
                return
            }
            _storageState = ParkingLocationStorageState.ReadFailed(
                t.message ?: t.javaClass.simpleName
            )
            return
        }

        if (data.isEmpty()) {
            _storageState = ParkingLocationStorageState.Corrupted("停车位置文件为空（0 字节）")
            return
        }

        val raw = runCatching { String(data, Charsets.UTF_8) }.getOrNull()
        if (raw == null) {
            _storageState = ParkingLocationStorageState.Corrupted("停车位置文件 UTF-8 解码失败")
            return
        }

        val root = runCatching { TripJsonCodec.parseJsonObjectStrict(raw) }.getOrElse { err ->
            _storageState = ParkingLocationStorageState.Corrupted("JSON 解析失败：${err.message}")
            return
        }

        val schemaVersion = (root["schemaVersion"] as? Number)?.toInt()
        if (schemaVersion != SCHEMA_VERSION) {
            _storageState = ParkingLocationStorageState.Corrupted("不支持的 schemaVersion=$schemaVersion")
            return
        }

        val rawRecords = root["records"] as? List<Any?>
        if (rawRecords == null) {
            _storageState = ParkingLocationStorageState.Corrupted("缺少 records 数组")
            return
        }

        val parsed = LinkedHashMap<String, ParkingLocationRecord>()
        for ((idx, item) in rawRecords.withIndex()) {
            val map = item as? Map<String, Any?> ?: run {
                _storageState = ParkingLocationStorageState.Corrupted("records[$idx] 不是 JSON 对象")
                return
            }
            val rawKey = (map["vehicleKey"] as? String)?.trim()
            if (rawKey.isNullOrEmpty()) {
                _storageState = ParkingLocationStorageState.Corrupted("records[$idx] 缺少 vehicleKey")
                return
            }
            val normKey = ParkingLocationCaptureEngine.normalizeVehicleKey(rawKey)
            if (parsed.containsKey(normKey)) {
                _storageState = ParkingLocationStorageState.Corrupted("存在重复的 vehicleKey=$normKey")
                return
            }
            val lat = (map["latitudeWGS84"] as? Number)?.toDouble()
            val lon = (map["longitudeWGS84"] as? Number)?.toDouble()
            val acc = (map["horizontalAccuracyMeters"] as? Number)?.toDouble()
            val parkedAt = (map["parkedAt"] as? Number)?.toDouble()
            val source = ParkingLocationSource.fromRaw(map["source"] as? String)
            val isUncertain = map["isUncertain"] as? Boolean
            if (lat == null || lon == null || !ParkingLocationCaptureEngine.isValidCoordinate(lat, lon) ||
                acc == null || !acc.isFinite() || acc < 0.0 ||
                parkedAt == null || !parkedAt.isFinite() || parkedAt <= 0.0 ||
                source == null || isUncertain == null
            ) {
                _storageState = ParkingLocationStorageState.Corrupted("records[$idx] 字段校验失败")
                return
            }
            parsed[normKey] = ParkingLocationRecord(
                vehicleKey = normKey,
                vehicleName = (map["vehicleName"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
                latitudeWGS84 = lat,
                longitudeWGS84 = lon,
                horizontalAccuracyMeters = acc,
                parkedAt = parkedAt,
                source = source,
                isUncertain = isUncertain,
                sourceTripId = (map["sourceTripId"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
                note = (map["note"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            )
        }

        recordsByVehicleKey.putAll(parsed)
        _storageState = ParkingLocationStorageState.Healthy
    }

    @Throws(ParkingLocationStoreError::class)
    private fun persistLocked(map: Map<String, ParkingLocationRecord>) {
        val sortedRecords = map.values.sortedBy { it.vehicleKey }
        val json = encodeDocument(sortedRecords)
        try {
            fileSystem.createDirectory(storageDir, fileProtection = true)
            fileSystem.writeAtomic(json.toByteArray(Charsets.UTF_8), storageFile, fileProtection = true)
        } catch (t: Throwable) {
            throw ParkingLocationStoreError.IOFailed(t.message ?: t.javaClass.simpleName)
        }
    }

    private fun encodeDocument(records: List<ParkingLocationRecord>): String {
        fun esc(s: String): String = "\"${TripJsonCodec.escapeJsonString(s)}\""
        fun optStr(s: String?): String = if (s != null) esc(s) else "null"
        val sb = StringBuilder(records.size * 240 + 128)
        sb.append("{\n")
        sb.append("  \"records\": [")
        if (records.isNotEmpty()) {
            sb.append('\n')
            records.forEachIndexed { idx, r ->
                sb.append("    {\n")
                sb.append("      \"horizontalAccuracyMeters\": ").append(String.format(Locale.US, "%.2f", r.horizontalAccuracyMeters)).append(",\n")
                sb.append("      \"isUncertain\": ").append(r.isUncertain).append(",\n")
                sb.append("      \"latitudeWGS84\": ").append(String.format(Locale.US, "%.6f", r.latitudeWGS84)).append(",\n")
                sb.append("      \"longitudeWGS84\": ").append(String.format(Locale.US, "%.6f", r.longitudeWGS84)).append(",\n")
                sb.append("      \"note\": ").append(optStr(r.note)).append(",\n")
                sb.append("      \"parkedAt\": ").append(String.format(Locale.US, "%.3f", r.parkedAt)).append(",\n")
                sb.append("      \"source\": ").append(esc(r.source.rawValue)).append(",\n")
                sb.append("      \"sourceTripId\": ").append(optStr(r.sourceTripId)).append(",\n")
                sb.append("      \"vehicleKey\": ").append(esc(r.vehicleKey)).append(",\n")
                sb.append("      \"vehicleName\": ").append(optStr(r.vehicleName)).append("\n")
                sb.append("    }")
                if (idx < records.lastIndex) sb.append(',')
                sb.append('\n')
            }
            sb.append("  ")
        }
        sb.append("],\n")
        sb.append("  \"schemaVersion\": ").append(SCHEMA_VERSION).append("\n")
        sb.append("}\n")
        return sb.toString()
    }

    companion object {
        const val FILE_NAME: String = "parking_locations.json"
        const val SCHEMA_VERSION: Int = 1
        private const val TIMESTAMP_EPSILON_SEC: Double = 1e-6
    }
}
