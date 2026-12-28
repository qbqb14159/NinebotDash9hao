// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import java.io.File
import java.util.Locale

/**
 * Standalone vehicle profile record persisted locally for multi-vehicle display names
 * and included in F07 extended backup bundles (`vehicleProfiles`).
 */
data class VehicleProfileRecord(
    val vehicleKey: String,
    val displayName: String,
    val batteryDeviceUUID: String? = null,
    val updatedAt: Double = System.currentTimeMillis() / 1000.0
)

/**
 * Fail-closed local registry store for vehicle profiles (`<storageDir>/VehicleProfiles/profiles.json`).
 * Supports F07 R2/R3 full persistence digests and lock-protected forward/rollback CAS mutations.
 */
class VehicleProfileRegistryStore(
    storageDir: File,
    private val fileSystem: TripFileSystem = DefaultTripFileSystem()
) : VehicleProfileBackupAdapter {
    sealed class StorageState {
        data object Healthy : StorageState()
        data class Corrupted(val reason: String) : StorageState()
        data class IOFailure(val error: TripPersistenceError) : StorageState()
    }

    enum class ForwardWriteOutcome {
        WRITTEN,
        CONCURRENT_CONFLICT
    }

    class StorageUnhealthyException(message: String) : Exception(message)

    val profilesFile: File = File(File(storageDir, "VehicleProfiles"), "profiles.json")

    private val lock = Any()
    private val profilesByKey = LinkedHashMap<String, VehicleProfileRecord>()
    private var _storageState: StorageState = StorageState.Healthy

    val storageState: StorageState
        get() = synchronized(lock) { _storageState }

    init {
        reloadFromDiskLocked()
    }

    private fun reloadFromDiskLocked() {
        when (val probe = fileSystem.probeFileExistence(profilesFile)) {
            is FileExistenceOutcome.NotFound -> {
                profilesByKey.clear()
                _storageState = StorageState.Healthy
            }
            is FileExistenceOutcome.IOFailure -> {
                _storageState = StorageState.IOFailure(probe.error)
            }
            is FileExistenceOutcome.Exists -> {
                try {
                    val raw = String(fileSystem.readData(profilesFile), Charsets.UTF_8)
                    val decoded = decodeRegistryStrict(raw)
                    profilesByKey.clear()
                    profilesByKey.putAll(decoded)
                    _storageState = StorageState.Healthy
                } catch (t: Throwable) {
                    if (TripPersistenceError.isFileNotFoundError(t)) {
                        profilesByKey.clear()
                        _storageState = StorageState.Healthy
                    } else if (t is java.io.IOException || t is TripPersistenceError) {
                        _storageState = StorageState.IOFailure(TripPersistenceError.classify(t))
                    } else {
                        _storageState = StorageState.Corrupted(t.message ?: "车辆档案 JSON 损坏")
                    }
                }
            }
        }
    }

    private fun requireHealthyLocked() {
        when (val st = _storageState) {
            is StorageState.Healthy -> Unit
            is StorageState.Corrupted -> throw StorageUnhealthyException("车辆档案存储损坏：${st.reason}")
            is StorageState.IOFailure -> throw StorageUnhealthyException("车辆档案存储读取失败：${st.error.userFacingMessage}")
        }
    }

    fun loadAll(): Map<String, VehicleProfileRecord> = synchronized(lock) {
        LinkedHashMap(profilesByKey)
    }

    override fun allProfiles(): Map<String, String> = synchronized(lock) {
        val out = LinkedHashMap<String, String>()
        for ((k, v) in profilesByKey) {
            out[k] = v.displayName
        }
        out
    }

    override fun rawProfile(vehicleId: String): String? = synchronized(lock) {
        profilesByKey[normalizeKey(vehicleId)]?.displayName
    }

    override fun replaceProfile(vehicleId: String, label: String?) {
        val key = normalizeKey(vehicleId)
        if (key.isEmpty()) return
        val clean = label?.trim()?.takeIf { it.isNotEmpty() }
        if (clean == null) {
            deleteProfile(key)
        } else {
            upsertProfile(vehicleKey = key, displayName = clean)
        }
    }

    override fun compareAndSetProfile(
        vehicleId: String,
        expectedLabel: String?,
        newLabel: String?
    ): Boolean = synchronized(lock) {
        requireHealthyLocked()
        val key = normalizeKey(vehicleId)
        if (key.isEmpty()) return@synchronized false
        val currentLabel = profilesByKey[key]?.displayName
        if (currentLabel != expectedLabel) {
            return@synchronized false
        }
        val clean = newLabel?.trim()?.takeIf { it.isNotEmpty() }
        val candidate = LinkedHashMap(profilesByKey)
        if (clean == null) {
            candidate.remove(key)
        } else {
            val prev = profilesByKey[key]
            candidate[key] = VehicleProfileRecord(
                vehicleKey = key,
                displayName = clean,
                batteryDeviceUUID = prev?.batteryDeviceUUID,
                updatedAt = System.currentTimeMillis() / 1000.0
            )
        }
        persistCandidateLocked(candidate)
        profilesByKey.clear()
        profilesByKey.putAll(candidate)
        true
    }

    @Throws(StorageUnhealthyException::class)
    fun loadAllThrowing(): Map<String, VehicleProfileRecord> = synchronized(lock) {
        requireHealthyLocked()
        LinkedHashMap(profilesByKey)
    }

    @Throws(StorageUnhealthyException::class, TripPersistenceError::class)
    fun upsertProfile(
        vehicleKey: String,
        displayName: String,
        batteryDeviceUUID: String? = null,
        updatedAt: Double = System.currentTimeMillis() / 1000.0
    ): VehicleProfileRecord = synchronized(lock) {
        requireHealthyLocked()
        val key = normalizeKey(vehicleKey)
        require(key.isNotEmpty()) { "vehicleKey 不能为空" }
        val cleanName = displayName.trim()
        require(cleanName.isNotEmpty()) { "displayName 不能为空" }
        val record = VehicleProfileRecord(
            vehicleKey = key,
            displayName = cleanName,
            batteryDeviceUUID = batteryDeviceUUID?.trim()?.takeIf { it.isNotEmpty() },
            updatedAt = updatedAt
        )
        val candidate = LinkedHashMap(profilesByKey)
        candidate[key] = record
        persistCandidateLocked(candidate)
        profilesByKey.clear()
        profilesByKey.putAll(candidate)
        record
    }

    @Throws(StorageUnhealthyException::class, TripPersistenceError::class)
    fun deleteProfile(vehicleKey: String): Boolean = synchronized(lock) {
        requireHealthyLocked()
        val key = normalizeKey(vehicleKey)
        if (!profilesByKey.containsKey(key)) return@synchronized false
        val candidate = LinkedHashMap(profilesByKey)
        candidate.remove(key)
        persistCandidateLocked(candidate)
        profilesByKey.clear()
        profilesByKey.putAll(candidate)
        true
    }

    /**
     * F07 R2/R3: Lock-protected forward CAS write.
     * Writes [record] ONLY if current persisted digest for [vehicleKey] equals [expectedPreviousDigest]
     * (`null` means must currently be absent).
     */
    @Throws(StorageUnhealthyException::class, TripPersistenceError::class)
    fun saveProfileForwardIfMatchingPreviousDigestThrowing(
        record: VehicleProfileRecord,
        forKey: String,
        expectedPreviousDigest: String?
    ): ForwardWriteOutcome = synchronized(lock) {
        requireHealthyLocked()
        val key = normalizeKey(forKey)
        val currentDigest = profilesByKey[key]?.let { persistenceDigestHexThrowing(it) }
        if (currentDigest != expectedPreviousDigest) {
            return@synchronized ForwardWriteOutcome.CONCURRENT_CONFLICT
        }
        val candidate = LinkedHashMap(profilesByKey)
        candidate[key] = record.copy(vehicleKey = key)
        persistCandidateLocked(candidate)
        profilesByKey.clear()
        profilesByKey.putAll(candidate)
        ForwardWriteOutcome.WRITTEN
    }

    /**
     * F07 R2/R3: Lock-protected rollback CAS write/delete.
     * Returns `false` (preserving external edits) if current digest != [expectedCurrentDigest].
     */
    @Throws(StorageUnhealthyException::class, TripPersistenceError::class)
    fun replaceProfileIfMatchingDigestThrowing(
        replacement: VehicleProfileRecord?,
        forKey: String,
        expectedCurrentDigest: String
    ): Boolean = synchronized(lock) {
        requireHealthyLocked()
        val key = normalizeKey(forKey)
        val current = profilesByKey[key] ?: return@synchronized false
        if (persistenceDigestHexThrowing(current) != expectedCurrentDigest) {
            return@synchronized false
        }
        val candidate = LinkedHashMap(profilesByKey)
        if (replacement == null) {
            candidate.remove(key)
        } else {
            candidate[key] = replacement.copy(vehicleKey = key)
        }
        persistCandidateLocked(candidate)
        profilesByKey.clear()
        profilesByKey.putAll(candidate)
        true
    }

    private fun persistCandidateLocked(candidate: Map<String, VehicleProfileRecord>) {
        try {
            profilesFile.parentFile?.let { fileSystem.createDirectory(it, fileProtection = true) }
            val json = encodeRegistry(candidate)
            fileSystem.writeAtomic(json.toByteArray(Charsets.UTF_8), profilesFile, fileProtection = true)
        } catch (t: Throwable) {
            throw TripPersistenceError.classify(t)
        }
    }

    companion object {
        const val SCHEMA_VERSION: Int = 1

        fun normalizeKey(raw: String): String =
            raw.trim().uppercase(Locale.US)

        fun persistenceDigestHexThrowing(record: VehicleProfileRecord): String {
            val sb = StringBuilder(160)
            appendRecordJson(sb, record)
            return TripRecorderStore.sha256Hex(sb.toString().toByteArray(Charsets.UTF_8))
        }

        internal fun encodeRecordJson(record: VehicleProfileRecord): String {
            val sb = StringBuilder(160)
            appendRecordJson(sb, record)
            return sb.toString()
        }

        internal fun decodeRecordJson(raw: String): VehicleProfileRecord {
            val m = TripJsonCodec.parseJsonObjectStrict(raw)
            return mapToRecord(m)
        }

        private fun encodeRegistry(map: Map<String, VehicleProfileRecord>): String {
            val sb = StringBuilder(map.size * 160 + 64)
            sb.append("{\n")
            sb.append("  \"schemaVersion\": ").append(SCHEMA_VERSION).append(",\n")
            sb.append("  \"profiles\": {")
            val keys = map.keys.sorted()
            if (keys.isNotEmpty()) {
                sb.append('\n')
                keys.forEachIndexed { idx, key ->
                    val rec = map[key] ?: return@forEachIndexed
                    sb.append("    \"").append(TripJsonCodec.escapeJsonString(key)).append("\": ")
                    appendRecordJson(sb, rec)
                    if (idx < keys.lastIndex) sb.append(',')
                    sb.append('\n')
                }
                sb.append("  ")
            }
            sb.append("}\n")
            sb.append("}\n")
            return sb.toString()
        }

        private fun appendRecordJson(sb: StringBuilder, rec: VehicleProfileRecord) {
            sb.append('{')
            if (rec.batteryDeviceUUID != null) {
                sb.append("\"batteryDeviceUUID\":\"").append(TripJsonCodec.escapeJsonString(rec.batteryDeviceUUID)).append("\",")
            }
            sb.append("\"displayName\":\"").append(TripJsonCodec.escapeJsonString(rec.displayName)).append("\",")
            sb.append("\"updatedAt\":").append(String.format(Locale.US, "%.4f", rec.updatedAt)).append(',')
            sb.append("\"vehicleKey\":\"").append(TripJsonCodec.escapeJsonString(rec.vehicleKey)).append('"')
            sb.append('}')
        }

        @Suppress("UNCHECKED_CAST")
        private fun decodeRegistryStrict(raw: String): Map<String, VehicleProfileRecord> {
            val root = TripJsonCodec.parseJsonObjectStrict(raw)
            val version = (root["schemaVersion"] as? Number)?.toInt()
                ?: error("VehicleProfiles 缺少 schemaVersion")
            if (version < 1 || version > SCHEMA_VERSION) {
                error("不支持的 VehicleProfiles 版本：$version")
            }
            val profilesObj = root["profiles"] as? Map<String, Any?>
                ?: error("VehicleProfiles 缺少 profiles 字段")
            val out = LinkedHashMap<String, VehicleProfileRecord>()
            for ((k, v) in profilesObj) {
                val recMap = v as? Map<String, Any?> ?: error("VehicleProfiles 条目($k) 不是对象")
                val rec = mapToRecord(recMap)
                out[normalizeKey(k)] = rec
            }
            return out
        }

        private fun mapToRecord(m: Map<String, Any?>): VehicleProfileRecord {
            val key = normalizeKey(m["vehicleKey"] as? String ?: error("缺少 vehicleKey"))
            val name = (m["displayName"] as? String)?.trim().orEmpty()
            if (key.isEmpty() || name.isEmpty()) error("vehicleKey 或 displayName 为空")
            val batt = (m["batteryDeviceUUID"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val updatedAt = (m["updatedAt"] as? Number)?.toDouble()?.takeIf { it.isFinite() } ?: 0.0
            return VehicleProfileRecord(
                vehicleKey = key,
                displayName = name,
                batteryDeviceUUID = batt,
                updatedAt = updatedAt
            )
        }
    }
}
