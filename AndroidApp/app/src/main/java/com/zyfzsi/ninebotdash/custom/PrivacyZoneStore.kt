// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy
import com.zyfzsi.ninebotdash.core.custom.PrivacyZone
import com.zyfzsi.ninebotdash.core.custom.PrivacyZoneStorageState
import java.io.File
import java.util.Locale
import java.util.UUID

/**
 * F06: Local-only fail-closed JSON store for user privacy zones (`privacy_zones.json`, `schemaVersion = 1`).
 *
 * Strict security & persistence invariants (1:1 with iOS `PrivacyZoneStore`):
 * - Strictly local-only: NEVER exported into `.ndtrips.json` backups and NEVER synced to cloud folders.
 * - Fail-closed on corruption / I/O failure: blocks mutations, surfaces unhealthy [storageState],
 *   and forces [makePolicy] to return `PrivacyMaskingPolicy.unavailable(...)` so NO unmasked route
 *   can ever leak to share posters, periodic footprints, GPX, or CSV exports.
 */
class PrivacyZoneStore(
    val storageDir: File,
    private val fileSystem: TripFileSystem = DefaultTripFileSystem()
) {
    sealed class StoreError(val userFacingMessage: String) : Exception(userFacingMessage) {
        data class StorageUnavailable(val reason: String) : StoreError(reason)
        data class InvalidArgument(val reason: String) : StoreError(reason)
        data class PersistFailed(val reason: String) : StoreError(reason)
    }

    private val lock = Any()
    private val file: File get() = File(storageDir, FILE_NAME)

    private var cachedZones: MutableList<PrivacyZone> = mutableListOf()
    private var _storageState: PrivacyZoneStorageState = PrivacyZoneStorageState.Healthy
    private var loaded: Boolean = false

    val storageState: PrivacyZoneStorageState
        get() = synchronized(lock) {
            ensureLoadedLocked()
            _storageState
        }

    fun reload() {
        synchronized(lock) {
            loaded = false
            ensureLoadedLocked()
        }
    }

    fun allZones(): List<PrivacyZone> = synchronized(lock) {
        ensureLoadedLocked()
        if (!_storageState.isHealthy) return@synchronized emptyList()
        cachedZones.sortedByDescending { it.updatedAt }
    }

    /**
     * Builds a fail-closed [PrivacyMaskingPolicy].
     * If `privacy_zones.json` is corrupted or unreadable, returns `PrivacyMaskingPolicy.unavailable(...)`.
     */
    fun makePolicy(
        maskStartEndRegion: Boolean = false,
        startEndRadiusMeters: Double = PrivacyZone.DEFAULT_RADIUS_METERS
    ): PrivacyMaskingPolicy = synchronized(lock) {
        ensureLoadedLocked()
        val state = _storageState
        if (!state.isHealthy) {
            return@synchronized PrivacyMaskingPolicy.unavailable(
                state.failureMessage ?: "隐私区域存储不可用"
            )
        }
        PrivacyMaskingPolicy(
            maskStartEndRegion = maskStartEndRegion,
            startEndRadiusMeters = startEndRadiusMeters,
            customZones = cachedZones.toList(),
            isStorageHealthy = true,
            storageFailureReason = null
        )
    }

    @Throws(StoreError::class)
    fun upsertZone(zone: PrivacyZone): PrivacyZone = synchronized(lock) {
        ensureLoadedLocked()
        requireHealthyLocked()
        if (!zone.hasValidCoordinate) {
            throw StoreError.InvalidArgument("无效的隐私区域中心坐标")
        }
        val cleanName = zone.name.trim()
        if (cleanName.isEmpty()) {
            throw StoreError.InvalidArgument("隐私区域名称不能为空")
        }
        val sanitized = zone.copy(
            id = zone.id.trim().ifEmpty { UUID.randomUUID().toString() },
            name = cleanName,
            radiusMeters = zone.sanitizedRadiusMeters,
            updatedAt = if (zone.updatedAt.isFinite() && zone.updatedAt > 0.0) {
                zone.updatedAt
            } else {
                System.currentTimeMillis() / 1000.0
            }
        )
        val idx = cachedZones.indexOfFirst { it.id == sanitized.id }
        val prevSnapshot = cachedZones.toList()
        if (idx >= 0) {
            cachedZones[idx] = sanitized
        } else {
            cachedZones.add(sanitized)
        }
        try {
            persistLocked()
        } catch (t: Throwable) {
            cachedZones = prevSnapshot.toMutableList()
            throw StoreError.PersistFailed(t.message ?: "写入隐私区域失败")
        }
        sanitized
    }

    @Throws(StoreError::class)
    fun setZoneEnabled(zoneId: String, enabled: Boolean, nowSec: Double = System.currentTimeMillis() / 1000.0): PrivacyZone? =
        synchronized(lock) {
            ensureLoadedLocked()
            requireHealthyLocked()
            val idx = cachedZones.indexOfFirst { it.id == zoneId }
            if (idx < 0) return@synchronized null
            val prevSnapshot = cachedZones.toList()
            val updated = cachedZones[idx].copy(isEnabled = enabled, updatedAt = nowSec)
            cachedZones[idx] = updated
            try {
                persistLocked()
            } catch (t: Throwable) {
                cachedZones = prevSnapshot.toMutableList()
                throw StoreError.PersistFailed(t.message ?: "更新隐私区域状态失败")
            }
            updated
        }

    @Throws(StoreError::class)
    fun deleteZone(zoneId: String): Boolean = synchronized(lock) {
        ensureLoadedLocked()
        requireHealthyLocked()
        val prevSnapshot = cachedZones.toList()
        val removed = cachedZones.removeAll { it.id == zoneId }
        if (!removed) return@synchronized false
        try {
            persistLocked()
        } catch (t: Throwable) {
            cachedZones = prevSnapshot.toMutableList()
            throw StoreError.PersistFailed(t.message ?: "删除隐私区域失败")
        }
        true
    }

    private fun requireHealthyLocked() {
        val state = _storageState
        if (!state.isHealthy) {
            throw StoreError.StorageUnavailable(state.failureMessage ?: "隐私区域存储异常")
        }
    }

    private fun ensureLoadedLocked() {
        if (loaded) return
        loaded = true
        when (val probe = fileSystem.probeFileExistence(file)) {
            FileExistenceOutcome.NotFound -> {
                cachedZones = mutableListOf()
                _storageState = PrivacyZoneStorageState.Healthy
                return
            }
            is FileExistenceOutcome.IOFailure -> {
                cachedZones = mutableListOf()
                _storageState = PrivacyZoneStorageState.IOFailure(probe.error.userFacingMessage)
                return
            }
            FileExistenceOutcome.Exists -> Unit
        }
        val bytes = try {
            fileSystem.readData(file)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                cachedZones = mutableListOf()
                _storageState = PrivacyZoneStorageState.Healthy
            } else {
                cachedZones = mutableListOf()
                _storageState = PrivacyZoneStorageState.IOFailure(TripPersistenceError.classify(t).userFacingMessage)
            }
            return
        }
        val decoded = runCatching { decodeDocument(String(bytes, Charsets.UTF_8)) }
        decoded.onSuccess { zones ->
            cachedZones = zones.toMutableList()
            _storageState = PrivacyZoneStorageState.Healthy
        }.onFailure { err ->
            cachedZones = mutableListOf()
            _storageState = PrivacyZoneStorageState.Corrupted(err.message ?: "JSON 校验失败")
        }
    }

    private fun persistLocked() {
        fileSystem.createDirectory(storageDir, fileProtection = true)
        val payload = encodeDocument(cachedZones)
        fileSystem.writeAtomic(payload.toByteArray(Charsets.UTF_8), file, fileProtection = true)
    }

    companion object {
        const val FILE_NAME: String = "privacy_zones.json"
        const val CURRENT_SCHEMA_VERSION: Int = 1

        private fun encodeDocument(zones: List<PrivacyZone>): String {
            val sb = StringBuilder(zones.size * 180 + 64)
            sb.append("{\n")
            sb.append("  \"schemaVersion\": ").append(CURRENT_SCHEMA_VERSION).append(",\n")
            sb.append("  \"zones\": [")
            if (zones.isNotEmpty()) {
                sb.append('\n')
                zones.forEachIndexed { idx, z ->
                    sb.append("    {\n")
                    sb.append("      \"id\": \"").append(TripJsonCodec.escapeJsonString(z.id)).append("\",\n")
                    sb.append("      \"name\": \"").append(TripJsonCodec.escapeJsonString(z.sanitizedName)).append("\",\n")
                    sb.append("      \"centerLatitude\": ").append(String.format(Locale.US, "%.7f", z.centerLatitude)).append(",\n")
                    sb.append("      \"centerLongitude\": ").append(String.format(Locale.US, "%.7f", z.centerLongitude)).append(",\n")
                    sb.append("      \"radiusMeters\": ").append(String.format(Locale.US, "%.1f", z.sanitizedRadiusMeters)).append(",\n")
                    sb.append("      \"isEnabled\": ").append(z.isEnabled).append(",\n")
                    sb.append("      \"createdAt\": ").append(String.format(Locale.US, "%.3f", z.createdAt)).append(",\n")
                    sb.append("      \"updatedAt\": ").append(String.format(Locale.US, "%.3f", z.updatedAt)).append("\n")
                    sb.append("    }")
                    if (idx < zones.lastIndex) sb.append(',')
                    sb.append('\n')
                }
                sb.append("  ")
            }
            sb.append("]\n")
            sb.append("}\n")
            return sb.toString()
        }

        @Suppress("UNCHECKED_CAST")
        private fun decodeDocument(raw: String): List<PrivacyZone> {
            val root = TripJsonCodec.parseJsonObjectStrict(raw)
            val schema = (root["schemaVersion"] as? Number)?.toInt()
                ?: error("Missing schemaVersion")
            if (schema != CURRENT_SCHEMA_VERSION) {
                error("Unsupported schemaVersion: $schema")
            }
            val arr = root["zones"] as? List<Any?> ?: error("Missing zones array")
            val out = ArrayList<PrivacyZone>(arr.size)
            val seenIds = HashSet<String>()
            for (entry in arr) {
                val m = entry as? Map<String, Any?> ?: error("Zone entry is not an object")
                val id = (m["id"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: error("Zone missing id")
                if (!seenIds.add(id)) error("Duplicate zone id: $id")
                val name = (m["name"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: error("Zone missing name")
                val lat = (m["centerLatitude"] as? Number)?.toDouble()
                    ?: error("Zone missing centerLatitude")
                val lon = (m["centerLongitude"] as? Number)?.toDouble()
                    ?: error("Zone missing centerLongitude")
                val radius = (m["radiusMeters"] as? Number)?.toDouble()
                    ?: error("Zone missing radiusMeters")
                val enabled = m["isEnabled"] as? Boolean ?: error("Zone missing isEnabled")
                val createdAt = (m["createdAt"] as? Number)?.toDouble() ?: error("Zone missing createdAt")
                val updatedAt = (m["updatedAt"] as? Number)?.toDouble() ?: createdAt
                if (!TripGeoMath.isValidCoordinate(lat, lon)) {
                    error("Zone '$id' has invalid coordinate")
                }
                if (!radius.isFinite() || radius < PrivacyZone.MIN_RADIUS_METERS || radius > PrivacyZone.MAX_RADIUS_METERS) {
                    error("Zone '$id' has out-of-range radiusMeters: $radius")
                }
                if (!createdAt.isFinite() || !updatedAt.isFinite()) {
                    error("Zone '$id' has non-finite timestamp")
                }
                out.add(
                    PrivacyZone(
                        id = id,
                        name = name,
                        centerLatitude = lat,
                        centerLongitude = lon,
                        radiusMeters = radius,
                        isEnabled = enabled,
                        createdAt = createdAt,
                        updatedAt = updatedAt
                    )
                )
            }
            return out
        }
    }
}
