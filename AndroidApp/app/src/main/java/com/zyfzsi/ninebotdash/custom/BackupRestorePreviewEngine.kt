// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarMetadata
import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarStore
import com.zyfzsi.ninebotdash.core.custom.TripManualMarker
import com.zyfzsi.ninebotdash.core.custom.TripManualMarkerBundle
import com.zyfzsi.ninebotdash.core.custom.TripManualMarkerKind
import com.zyfzsi.ninebotdash.core.hottheme.MiniJson
import java.io.File
import java.security.MessageDigest
import java.time.Instant
import java.util.Locale
import java.util.UUID
import java.util.concurrent.locks.ReentrantLock
import kotlin.math.abs
import kotlin.math.max

// MARK: - Vehicle Profile Storage Abstraction (Local-Only Backup Scope)

interface VehicleProfileBackupAdapter {
    fun allProfiles(): Map<String, String>
    fun rawProfile(vehicleId: String): String?
    fun replaceProfile(vehicleId: String, label: String?)
    fun compareAndSetProfile(vehicleId: String, expectedLabel: String?, newLabel: String?): Boolean
}

class InMemoryVehicleProfileStore(
    initial: Map<String, String> = emptyMap()
) : VehicleProfileBackupAdapter {
    private val lock = Any()
    private val map = LinkedHashMap<String, String>(initial)

    override fun allProfiles(): Map<String, String> = synchronized(lock) { LinkedHashMap(map) }
    override fun rawProfile(vehicleId: String): String? = synchronized(lock) { map[vehicleId] }
    override fun replaceProfile(vehicleId: String, label: String?) {
        synchronized(lock) {
            if (label == null) map.remove(vehicleId) else map[vehicleId] = label
        }
    }
    override fun compareAndSetProfile(vehicleId: String, expectedLabel: String?, newLabel: String?): Boolean = synchronized(lock) {
        if (map[vehicleId] != expectedLabel) return@synchronized false
        if (newLabel == null) map.remove(vehicleId) else map[vehicleId] = newLabel
        true
    }
}

// MARK: - Extended Backup Bundle (1:1 Bidirectional Wire-Compatibility with iOS v1/v2)

data class ExtendedTripBackupBundle(
    val bundleVersion: Int = MAX_SUPPORTED_BUNDLE_VERSION,
    val exportedAt: Double = System.currentTimeMillis() / 1000.0,
    val sourcePlatform: String = "android",
    val trips: List<RecordedTrip>,
    val deletedSessionIds: List<String> = emptyList(),
    val sidecars: Map<String, RideTripSidecarMetadata>? = null,
    val manualMarkers: List<TripManualMarker>? = null,
    val vehicleProfiles: Map<String, String>? = null
) {
    companion object {
        const val MAX_SUPPORTED_BUNDLE_VERSION: Int = 2
    }
}

// MARK: - Restore Transaction Manifest & Recovery Models

enum class RestoreTransactionPhase(val rawValue: String) {
    PREPARING("preparing"),
    APPLYING("applying"),
    COMMITTED("committed"),
    ROLLING_BACK("rolling_back"),
    ROLLED_BACK("rolled_back"),
    ROLLBACK_INCOMPLETE("rollback_incomplete"),
    BLOCKED("blocked");

    companion object {
        fun fromRaw(raw: String?): RestoreTransactionPhase? =
            entries.firstOrNull { it.rawValue == raw }
    }
}

/**
 * Snapshot entry for any transactional entity (trip, sidecar, manual marker, vehicle profile).
 * Tracks both pre-write full digest and post-write full digest so rollback NEVER clobbers
 * concurrent external modifications.
 *
 * NOTE: Absence of an entry in `manifest.tripSnapshots` means the entity has NOT been processed yet
 * (distinguished from `existedBefore = false`, which means confirmed absent right before writing).
 */
data class RestoreEntitySnapshot(
    val entityId: String,
    val existedBefore: Boolean,
    val snapshotFileName: String? = null,
    val preWriteDigest: String? = null,
    val postWriteDigest: String? = null
)

data class RestoreTransactionManifest(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val txId: String,
    var phase: RestoreTransactionPhase = RestoreTransactionPhase.PREPARING,
    val createdAt: Double = System.currentTimeMillis() / 1000.0,
    var updatedAt: Double = createdAt,
    var lastError: String? = null,
    /** Deterministic target trip IDs pre-allocated before first mutation for copies AND restored deleted trips. */
    val allocatedTargetIdBySourceId: LinkedHashMap<String, String> = LinkedHashMap(),
    /** Planned target trip IDs (informational only; startup recovery NEVER deletes IDs without a snapshot). */
    val plannedTripIds: MutableList<String> = mutableListOf(),
    val tripSnapshots: LinkedHashMap<String, RestoreEntitySnapshot> = LinkedHashMap(),
    val sidecarSnapshots: LinkedHashMap<String, RestoreEntitySnapshot> = LinkedHashMap(),
    val markerSnapshots: LinkedHashMap<String, RestoreEntitySnapshot> = LinkedHashMap(),
    val vehicleSnapshots: LinkedHashMap<String, RestoreEntitySnapshot> = LinkedHashMap()
) {
    companion object {
        const val CURRENT_SCHEMA_VERSION: Int = 1
    }
}

data class RestoreStartupRecoveryReport(
    val recoveredTxIds: List<String> = emptyList(),
    val blockedTxIds: List<String> = emptyList(),
    val errors: List<String> = emptyList()
)

data class BackupRestoreFaultInjector(
    val onBeforeTripSave: ((tripId: String, isOverwrite: Boolean) -> Unit)? = null,
    val onAfterTripSave: ((tripId: String, index: Int) -> Unit)? = null,
    val onBeforeCommitPersist: ((txId: String) -> Unit)? = null,
    val onRollbackDeleteMarker: ((markerId: String) -> Unit)? = null,
    val onSimulateCrashAfterItemIndex: Int? = null
)

// MARK: - Preview & Restore Models

enum class BackupPreviewCategory(val rawValue: String, val displayName: String) {
    NEW("new", "可新增"),
    EXACT_DUPLICATE("exact_duplicate", "完全重复"),
    ID_CONFLICT("id_conflict", "内容冲突"),
    SUSPECTED_DUPLICATE("suspected_duplicate", "疑似重复"),
    DELETED_LOCALLY("deleted_locally", "本地已删除"),
    CORRUPTED_OR_UNSUPPORTED("corrupted_or_unsupported", "损坏/不支持")
}

data class BackupLocalItemSnapshot(
    val tripId: String,
    val existed: Boolean,
    val fullDigest: String?,
    val updatedAt: Double?,
    val hasTombstone: Boolean
)

data class BackupPreviewItem(
    val id: String,
    val indexInBackup: Int,
    val category: BackupPreviewCategory,
    val trip: RecordedTrip? = null,
    val estimatedBytes: Int = 0,
    val reason: String? = null,
    val sidecar: RideTripSidecarMetadata? = null,
    val manualMarkers: List<TripManualMarker> = emptyList()
)

data class BackupRestorePreviewReport(
    val detectedFormat: String,
    val bundleVersion: Int?,
    val exportedAt: Double?,
    val sourcePlatform: String?,
    val isVersionSupported: Boolean,
    val totalTripCount: Int,
    val dateRangeStart: Double?,
    val dateRangeEnd: Double?,
    val totalDistanceMeters: Double,
    val newItems: List<BackupPreviewItem>,
    val exactDuplicateItems: List<BackupPreviewItem>,
    val idConflictItems: List<BackupPreviewItem>,
    val suspectedDuplicateItems: List<BackupPreviewItem>,
    val deletedLocallyItems: List<BackupPreviewItem>,
    val corruptedOrUnsupportedItems: List<BackupPreviewItem>,
    val estimatedAdditionalStorageBytes: Int,
    val deletedSessionIdsInBackup: List<String>,
    val sidecarsInBackup: Map<String, RideTripSidecarMetadata>,
    val manualMarkersInBackup: List<TripManualMarker>,
    val vehicleProfilesInBackup: Map<String, String>,
    val associatedDataWarnings: List<String>,
    val localStoreRevision: String,
    val localSnapshotsByTripId: Map<String, BackupLocalItemSnapshot>,
    val isLocalStateUncertain: Boolean = false,
    val activeSyncScopeId: String? = null
) {
    val allItems: List<BackupPreviewItem>
        get() = newItems + exactDuplicateItems + idConflictItems +
            suspectedDuplicateItems + deletedLocallyItems + corruptedOrUnsupportedItems
}

enum class BackupConflictDecision(val rawValue: String, val displayName: String) {
    SKIP("skip", "跳过"),
    IMPORT_AS_NEW_ONLY("import_as_new_only", "仅新增"),
    OVERWRITE_LOCAL("overwrite_local", "覆盖本地"),
    IMPORT_AS_NEW_COPY("import_as_new_copy", "保留副本"),
    RESTORE_IGNORING_LOCAL_DELETION("restore_ignoring_local_deletion", "恢复为新副本")
}

data class BackupRestorePlan(
    val decisionsByTripId: Map<String, BackupConflictDecision> = emptyMap(),
    val importDeletedTombstones: Boolean = true
) {
    companion object {
        val DEFAULT_SAFE = BackupRestorePlan()
    }
}

data class BackupRestoreProgress(
    val completedItems: Int,
    val totalItems: Int,
    val currentTripId: String?
) {
    val fractionCompleted: Double
        get() = if (totalItems <= 0) 1.0 else (completedItems.toDouble() / totalItems.toDouble()).coerceIn(0.0, 1.0)
}

enum class BackupRestoreItemOutcomeStatus {
    IMPORTED_NEW,
    OVERWRITTEN_LOCAL,
    IMPORTED_AS_COPY,
    RESTORED_DELETED_AS_NEW,
    SKIPPED_DUPLICATE,
    SKIPPED_CONFLICT,
    SKIPPED_DELETED,
    SKIPPED_CORRUPTED,
    FAILED,
    ROLLED_BACK
}

data class BackupRestoreItemOutcome(
    val sourceTripId: String,
    val persistedTripId: String?,
    val status: BackupRestoreItemOutcomeStatus,
    val message: String? = null
)

data class BackupRestoreExecutionReport(
    val importedCount: Int,
    val overwrittenCount: Int,
    val importedAsCopyCount: Int,
    val skippedDuplicateCount: Int,
    val skippedConflictCount: Int,
    val skippedDeletedCount: Int,
    val failedCount: Int,
    val importedIds: List<String>,
    val itemOutcomes: List<BackupRestoreItemOutcome>,
    val errors: List<String>,
    val committed: Boolean,
    val rolledBack: Boolean,
    val rollbackIncomplete: Boolean = false,
    val blockedBySync: Boolean = false,
    val txId: String? = null
) {
    val summaryText: String
        get() {
            if (blockedBySync) return "云同步正在进行中，已暂停恢复"
            if (rollbackIncomplete) return "恢复失败且回滚未完成，已保护现场并暂停云同步"
            if (rolledBack) return "恢复失败，已完整回滚"
            val parts = mutableListOf<String>()
            if (importedCount > 0) parts.add("新增 $importedCount 条")
            if (overwrittenCount > 0) parts.add("覆盖 $overwrittenCount 条")
            if (importedAsCopyCount > 0) parts.add("副本 $importedAsCopyCount 条")
            if (skippedDuplicateCount > 0) parts.add("跳过重复 $skippedDuplicateCount 条")
            if (skippedConflictCount > 0) parts.add("跳过冲突 $skippedConflictCount 条")
            if (skippedDeletedCount > 0) parts.add("跳过已删 $skippedDeletedCount 条")
            if (failedCount > 0) parts.add("失败 $failedCount 条")
            return if (parts.isEmpty()) "未导入任何新行程" else parts.joinToString(" · ")
        }
}

// MARK: - F07 Engine

object BackupRestorePreviewEngine {
    private val executionLock = ReentrantLock()

    internal const val TX_ROOT_DIR = "RestoreTransactions"
    private const val ORIGINALS_DIR = "Originals"
    private const val SIDECARS_DIR = "Sidecars"
    private const val MARKERS_DIR = "Markers"
    private const val VEHICLES_DIR = "Vehicles"
    private const val MANIFEST_FILE = "manifest.json"

    // MARK: - Full Local Content Digests (NOT NDTRIP-CANON-V2)

    fun computeTripFullDigest(trip: RecordedTrip): String =
        TripRecorderStore.localPersistenceDigestHexThrowing(trip)

    fun computeSidecarFullDigest(meta: RideTripSidecarMetadata): String =
        RideTripSidecarStore.persistenceDigestHexThrowing(meta)

    fun computeMarkerFullDigest(marker: TripManualMarker): String {
        val payload = listOf(
            marker.id,
            marker.tripId ?: "",
            marker.rideSessionId ?: "",
            marker.timestamp.toString(),
            marker.kind.rawValue,
            marker.elapsedSec?.toString() ?: "",
            marker.latitude?.toString() ?: "",
            marker.longitude?.toString() ?: "",
            marker.altitudeMeters?.toString() ?: "",
            marker.speedKmh?.toString() ?: "",
            marker.powerWatts?.toString() ?: "",
            marker.currentA?.toString() ?: "",
            marker.voltageV?.toString() ?: "",
            marker.socPercent?.toString() ?: "",
            marker.note ?: "",
            marker.isHistoricalManual.toString(),
            marker.isUnassignedFromRevert.toString(),
            marker.createdAt.toString(),
            marker.updatedAt.toString()
        ).joinToString("|")
        return sha256Hex("FULL-MARKER-V1|$payload")
    }

    fun computeVehicleProfileFullDigest(vehicleId: String, label: String): String {
        return sha256Hex("FULL-VEHICLE-V1|$vehicleId|$label")
    }

    private fun sha256Hex(input: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(input.toByteArray(Charsets.UTF_8))
        val sb = StringBuilder(digest.size * 2)
        for (b in digest) {
            sb.append(String.format(Locale.US, "%02x", b))
        }
        return sb.toString()
    }

    // MARK: - Unified Extended Backup Export

    @Throws(TripPersistenceError::class)
    fun exportExtendedBackupBundleJson(
        store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = null,
        manualMarkerStore: TripManualMarkerStore? = null,
        vehicleProfiles: Map<String, String>? = null,
        includeTombstones: Boolean = true,
        sourcePlatform: String = "android",
        exportedAt: Double = System.currentTimeMillis() / 1000.0,
        bundleVersion: Int = ExtendedTripBackupBundle.MAX_SUPPORTED_BUNDLE_VERSION
    ): ByteArray {
        val trips = store.loadAll()
        val tripIds = trips.mapTo(HashSet()) { it.id }

        val tombstones = if (includeTombstones) {
            when (val outcome = TripFolderSyncEngine.readLocalTombstonesOutcome(store.storageDir, store.underlyingFileSystem)) {
                is TripTombstoneReadOutcome.Loaded -> outcome.sessionIds.sorted()
                is TripTombstoneReadOutcome.IOFailure -> throw outcome.error
            }
        } else {
            emptyList()
        }

        val sidecars = if (sidecarStore != null) {
            val all = sidecarStore.allMetadata()
            val filtered = LinkedHashMap<String, RideTripSidecarMetadata>()
            for ((tid, meta) in all) {
                if (tid in tripIds) filtered[tid] = meta
            }
            if (filtered.isEmpty()) null else filtered
        } else {
            null
        }

        val markers = if (manualMarkerStore != null) {
            val state = manualMarkerStore.storageState
            if (state !is TripManualMarkerStore.StorageState.Healthy) {
                throw TripPersistenceError.IOFailed("手动打点存储状态异常，已阻止导出不完整备份")
            }
            val filtered = manualMarkerStore.exportBundle().markers.filter { it.tripId != null && it.tripId in tripIds }
            if (filtered.isEmpty()) null else filtered
        } else {
            null
        }

        val cleanProfiles = vehicleProfiles?.takeIf { it.isNotEmpty() }?.let { LinkedHashMap(it) }

        val bundle = ExtendedTripBackupBundle(
            bundleVersion = bundleVersion.coerceIn(1, ExtendedTripBackupBundle.MAX_SUPPORTED_BUNDLE_VERSION),
            exportedAt = exportedAt,
            sourcePlatform = sourcePlatform,
            trips = trips,
            deletedSessionIds = tombstones,
            sidecars = sidecars,
            manualMarkers = markers,
            vehicleProfiles = cleanProfiles
        )
        return encodeExtendedBundle(bundle).toByteArray(Charsets.UTF_8)
    }

    // MARK: - Read-Only Preview Inspection

    fun inspectBackup(
        file: File,
        store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = null,
        manualMarkerStore: TripManualMarkerStore? = null,
        outboxStore: TripSyncOutboxStore? = null,
        activeSyncScopeId: String? = null,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ): BackupRestorePreviewReport {
        return try {
            val bytes = fileSystem.readData(file)
            inspectBackup(
                data = bytes,
                fileName = file.name,
                store = store,
                sidecarStore = sidecarStore,
                manualMarkerStore = manualMarkerStore,
                outboxStore = outboxStore,
                activeSyncScopeId = activeSyncScopeId
            )
        } catch (t: Throwable) {
            emptyCorruptedReport("unknown", "无法读取备份文件：${t.message ?: t.javaClass.simpleName}")
        }
    }

    fun inspectBackup(
        data: ByteArray,
        fileName: String? = null,
        store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = null,
        manualMarkerStore: TripManualMarkerStore? = null,
        outboxStore: TripSyncOutboxStore? = null,
        activeSyncScopeId: String? = null
    ): BackupRestorePreviewReport {
        if (data.isEmpty()) {
            return emptyCorruptedReport("unknown", "备份文件为空（0 字节）")
        }

        val parsed = parseBackupData(data, fileName)
        val localTrips = store.loadAll()
        val localById = LinkedHashMap<String, RecordedTrip>(localTrips.size)
        val localDigestById = LinkedHashMap<String, String>(localTrips.size)
        for (t in localTrips) {
            localById[t.id] = t
            localDigestById[t.id] = computeTripFullDigest(t)
        }

        val deletedIds = LinkedHashSet<String>()
        val localStateWarnings = mutableListOf<String>()
        var isLocalStateUncertain = false
        when (val localTomb = TripFolderSyncEngine.readLocalTombstonesOutcome(store.storageDir, store.underlyingFileSystem)) {
            is TripTombstoneReadOutcome.Loaded -> deletedIds.addAll(localTomb.sessionIds)
            is TripTombstoneReadOutcome.IOFailure -> {
                isLocalStateUncertain = true
                localStateWarnings.add("读取本地删除墓碑失败（已阻止恢复以防复活）：${localTomb.error.userFacingMessage}")
            }
        }
        if (!activeSyncScopeId.isNullOrBlank()) {
            val effOutbox = outboxStore ?: TripSyncOutboxStore(store.storageDir, store.underlyingFileSystem)
            when (val p = effOutbox.readPendingDeletionEntriesOutcome(activeSyncScopeId)) {
                is TripOutboxReadOutcome.Loaded -> deletedIds.addAll(p.value.keys)
                is TripOutboxReadOutcome.IOFailure -> {
                    isLocalStateUncertain = true
                    localStateWarnings.add("读取待同步删除队列失败（已阻止恢复）：${p.error.userFacingMessage}")
                }
            }
            when (val c = effOutbox.readConfirmedDeletionsOutcome(activeSyncScopeId)) {
                is TripTombstoneReadOutcome.Loaded -> deletedIds.addAll(c.sessionIds)
                is TripTombstoneReadOutcome.IOFailure -> {
                    isLocalStateUncertain = true
                    localStateWarnings.add("读取已确认云删除列表失败（已阻止恢复）：${c.error.userFacingMessage}")
                }
            }
        }

        val localRevision = computeLocalRevision(localDigestById, deletedIds)
        val localSnapshots = LinkedHashMap<String, BackupLocalItemSnapshot>()

        val markersByTripId = HashMap<String, MutableList<TripManualMarker>>()
        for (m in parsed.manualMarkers) {
            val tid = m.tripId ?: continue
            if (tid.isNotBlank()) markersByTripId.getOrPut(tid) { mutableListOf() }.add(m)
        }

        val newItems = mutableListOf<BackupPreviewItem>()
        val exactDuplicates = mutableListOf<BackupPreviewItem>()
        val idConflicts = mutableListOf<BackupPreviewItem>()
        val suspectedDuplicates = mutableListOf<BackupPreviewItem>()
        val deletedLocally = mutableListOf<BackupPreviewItem>()
        val corruptedItems = mutableListOf<BackupPreviewItem>()

        var minStart: Double? = null
        var maxEnd: Double? = null
        var totalDistanceMeters = 0.0
        var estimatedAdditionalBytes = 0

        for (entry in parsed.entries) {
            if (!parsed.isVersionSupported) {
                corruptedItems.add(
                    BackupPreviewItem(
                        id = entry.trip?.id ?: entry.rawId ?: "unsupported-${entry.index}",
                        indexInBackup = entry.index,
                        category = BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED,
                        trip = entry.trip,
                        estimatedBytes = entry.estimatedBytes,
                        reason = entry.errorReason ?: "不支持的备份版本 v${parsed.bundleVersion ?: -1}"
                    )
                )
                continue
            }
            if (entry.errorReason != null || entry.trip == null || !TripRecorderStore.isValidRecordedTrip(entry.trip)) {
                corruptedItems.add(
                    BackupPreviewItem(
                        id = entry.rawId ?: "corrupted-${entry.index}",
                        indexInBackup = entry.index,
                        category = BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED,
                        estimatedBytes = entry.estimatedBytes,
                        reason = entry.errorReason ?: "行程记录字段缺失或数据损坏"
                    )
                )
                continue
            }

            val trip = entry.trip
            minStart = minStart?.let { minOf(it, trip.summary.startedAt) } ?: trip.summary.startedAt
            maxEnd = maxEnd?.let { maxOf(it, trip.summary.endedAt) } ?: trip.summary.endedAt
            totalDistanceMeters += max(0.0, trip.summary.distanceKm * 1000.0)

            val sc = parsed.sidecars[trip.id]
            val mks = markersByTripId[trip.id].orEmpty()
            val localTrip = localById[trip.id]
            if (localTrip == null && parsed.detectedFormat == "gpx") {
                val legacyId = GpxDeterministicFingerprint.legacyV1SessionIdFromTrackPoints(trip.trackPoints)
                val legacyTrip = if (legacyId != null && legacyId != trip.id) localById[legacyId] else null
                if (legacyTrip != null && GpxDeterministicFingerprint.matchesSameTrajectory(trip, legacyTrip)) {
                    exactDuplicates.add(
                        BackupPreviewItem(
                            id = trip.id,
                            indexInBackup = entry.index,
                            category = BackupPreviewCategory.EXACT_DUPLICATE,
                            trip = trip,
                            estimatedBytes = entry.estimatedBytes,
                            reason = "与本地旧版 GPX 记录轨迹完全一致",
                            sidecar = sc,
                            manualMarkers = mks
                        )
                    )
                    continue
                }
            }
            if (localTrip == null && parsed.detectedFormat == "csv") {
                val segCount = max(1, trip.segments?.size ?: 1)
                val legacyCandidates = LinkedHashSet<String>()
                // 1. Legacy Android CSV ID format: "${pts.size}|$startedAt|$endedAt|$segCount"
                legacyCandidates.add(
                    "csv-${GpxDeterministicFingerprint.fnv1a64Hex("${trip.trackPoints.size}|${trip.summary.startedAt}|${trip.summary.endedAt}|$segCount")}"
                )
                // 2. Legacy iOS CSV ID format: "${legacyV1GpxId}|$segCount"
                GpxDeterministicFingerprint.legacyV1SessionIdFromTrackPoints(trip.trackPoints)?.let { legacyGpxId ->
                    legacyCandidates.add("csv-${GpxDeterministicFingerprint.fnv1a64Hex("$legacyGpxId|$segCount")}")
                }
                val matchedLegacy = legacyCandidates.firstNotNullOfOrNull { candId ->
                    if (candId == trip.id) null
                    else localById[candId]?.takeIf { existing ->
                        max(1, existing.segments?.size ?: 1) == segCount &&
                            GpxDeterministicFingerprint.matchesSameTrajectory(trip, existing)
                    }
                }
                if (matchedLegacy != null) {
                    exactDuplicates.add(
                        BackupPreviewItem(
                            id = trip.id,
                            indexInBackup = entry.index,
                            category = BackupPreviewCategory.EXACT_DUPLICATE,
                            trip = trip,
                            estimatedBytes = entry.estimatedBytes,
                            reason = "与本地旧版 CSV 记录轨迹完全一致",
                            sidecar = sc,
                            manualMarkers = mks
                        )
                    )
                    continue
                }
            }
            val isDeleted = trip.id in deletedIds

            localSnapshots[trip.id] = BackupLocalItemSnapshot(
                tripId = trip.id,
                existed = localTrip != null,
                fullDigest = localTrip?.let { localDigestById[it.id] ?: computeTripFullDigest(it) },
                updatedAt = localTrip?.summary?.updatedAt,
                hasTombstone = isDeleted
            )

            if (isDeleted) {
                deletedLocally.add(
                    BackupPreviewItem(
                        id = trip.id,
                        indexInBackup = entry.index,
                        category = BackupPreviewCategory.DELETED_LOCALLY,
                        trip = trip,
                        estimatedBytes = entry.estimatedBytes,
                        reason = "该行程已在本地或同步目录中删除（默认防复活跳过；如恢复将分配新 ID）",
                        sidecar = sc,
                        manualMarkers = mks
                    )
                )
                continue
            }

            val backupDigest = computeTripFullDigest(trip)
            if (localTrip != null) {
                val localDigest = localDigestById[trip.id] ?: computeTripFullDigest(localTrip)
                if (localDigest == backupDigest) {
                    exactDuplicates.add(
                        BackupPreviewItem(
                            id = trip.id,
                            indexInBackup = entry.index,
                            category = BackupPreviewCategory.EXACT_DUPLICATE,
                            trip = trip,
                            estimatedBytes = entry.estimatedBytes,
                            reason = "与本地记录完全一致",
                            sidecar = sc,
                            manualMarkers = mks
                        )
                    )
                } else {
                    idConflicts.add(
                        BackupPreviewItem(
                            id = trip.id,
                            indexInBackup = entry.index,
                            category = BackupPreviewCategory.ID_CONFLICT,
                            trip = trip,
                            estimatedBytes = entry.estimatedBytes,
                            reason = "与本地同 ID 行程内容存在差异",
                            sidecar = sc,
                            manualMarkers = mks
                        )
                    )
                }
                continue
            }

            val suspected = findSuspectedDuplicate(trip, localTrips)
            if (suspected != null) {
                suspectedDuplicates.add(
                    BackupPreviewItem(
                        id = trip.id,
                        indexInBackup = entry.index,
                        category = BackupPreviewCategory.SUSPECTED_DUPLICATE,
                        trip = trip,
                        estimatedBytes = entry.estimatedBytes,
                        reason = "疑似与本地行程重复（起止时间与里程高度接近，ID 不同）",
                        sidecar = sc,
                        manualMarkers = mks
                    )
                )
                continue
            }

            estimatedAdditionalBytes += entry.estimatedBytes
            newItems.add(
                BackupPreviewItem(
                    id = trip.id,
                    indexInBackup = entry.index,
                    category = BackupPreviewCategory.NEW,
                    trip = trip,
                    estimatedBytes = entry.estimatedBytes,
                    sidecar = sc,
                    manualMarkers = mks
                )
            )
        }

        if (parsed.associatedDataWarnings.isNotEmpty() && parsed.entries.isEmpty()) {
            corruptedItems.add(
                BackupPreviewItem(
                    id = "associated-data-corrupted",
                    indexInBackup = 0,
                    category = BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED,
                    reason = parsed.associatedDataWarnings.joinToString("；")
                )
            )
        }

        return BackupRestorePreviewReport(
            detectedFormat = parsed.detectedFormat,
            bundleVersion = parsed.bundleVersion,
            exportedAt = parsed.exportedAt,
            sourcePlatform = parsed.sourcePlatform,
            isVersionSupported = parsed.isVersionSupported,
            totalTripCount = parsed.entries.size,
            dateRangeStart = minStart,
            dateRangeEnd = maxEnd,
            totalDistanceMeters = totalDistanceMeters,
            newItems = newItems,
            exactDuplicateItems = exactDuplicates,
            idConflictItems = idConflicts,
            suspectedDuplicateItems = suspectedDuplicates,
            deletedLocallyItems = deletedLocally,
            corruptedOrUnsupportedItems = corruptedItems,
            estimatedAdditionalStorageBytes = estimatedAdditionalBytes,
            deletedSessionIdsInBackup = parsed.deletedSessionIds,
            sidecarsInBackup = parsed.sidecars,
            manualMarkersInBackup = parsed.manualMarkers,
            vehicleProfilesInBackup = parsed.vehicleProfiles,
            associatedDataWarnings = parsed.associatedDataWarnings + localStateWarnings,
            localStoreRevision = localRevision,
            localSnapshotsByTripId = localSnapshots,
            isLocalStateUncertain = isLocalStateUncertain,
            activeSyncScopeId = activeSyncScopeId
        )
    }

    // MARK: - Transactional Restore Execution

    fun executeRestore(
        preview: BackupRestorePreviewReport,
        plan: BackupRestorePlan = BackupRestorePlan.DEFAULT_SAFE,
        store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = null,
        manualMarkerStore: TripManualMarkerStore? = null,
        vehicleProfileStore: VehicleProfileBackupAdapter? = null,
        outboxStore: TripSyncOutboxStore? = null,
        activeSyncScopeId: String? = preview.activeSyncScopeId,
        faultInjector: BackupRestoreFaultInjector? = null,
        onProgress: ((BackupRestoreProgress) -> Unit)? = null
    ): BackupRestoreExecutionReport {
        if (preview.isLocalStateUncertain) {
            return BackupRestoreExecutionReport(
                importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                skippedDuplicateCount = 0, skippedConflictCount = 0, skippedDeletedCount = 0,
                failedCount = preview.totalTripCount.coerceAtLeast(1),
                importedIds = emptyList(), itemOutcomes = emptyList(),
                errors = listOf("本地删除或同步状态读取不确定，已阻止执行恢复，请排查存储后重新预览") + preview.associatedDataWarnings,
                committed = false, rolledBack = false
            )
        }
        val lease = BackupRestoreSyncGate.tryAcquireRestore(store.storageDir, isStartupRecovery = false)
            ?: return BackupRestoreExecutionReport(
                importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                skippedDuplicateCount = 0, skippedConflictCount = 0, skippedDeletedCount = 0,
                failedCount = 0, importedIds = emptyList(), itemOutcomes = emptyList(),
                errors = listOf(
                    BackupRestoreSyncGate.blockedSyncReason(store.storageDir)
                        ?: "云同步进行中或存在未决恢复事务，已阻止并发恢复"
                ),
                committed = false, rolledBack = false, blockedBySync = true
            )

        val committedTrips = mutableListOf<RecordedTrip>()
        executionLock.lock()
        val report = try {
            executeRestoreLocked(
                preview = preview,
                plan = plan,
                store = store,
                sidecarStore = sidecarStore,
                manualMarkerStore = manualMarkerStore,
                vehicleProfileStore = vehicleProfileStore,
                outboxStore = outboxStore,
                activeSyncScopeId = activeSyncScopeId,
                faultInjector = faultInjector,
                onProgress = onProgress,
                committedTripsOut = committedTrips
            )
        } finally {
            executionLock.unlock()
            lease.close()
        }
        // Group 1: Publish committed trips to cloud sync hooks ONLY AFTER `.committed` is durable AND RestoreLease is released!
        if (report.committed && committedTrips.isNotEmpty()) {
            store.notifySyncHooksForCommittedTrips(committedTrips)
        }
        return report
    }

    private fun executeRestoreLocked(
        preview: BackupRestorePreviewReport,
        plan: BackupRestorePlan,
        store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore?,
        manualMarkerStore: TripManualMarkerStore?,
        vehicleProfileStore: VehicleProfileBackupAdapter?,
        outboxStore: TripSyncOutboxStore?,
        activeSyncScopeId: String?,
        faultInjector: BackupRestoreFaultInjector?,
        onProgress: ((BackupRestoreProgress) -> Unit)?,
        committedTripsOut: MutableList<RecordedTrip>
    ): BackupRestoreExecutionReport {
        val fs = store.underlyingFileSystem
        val items = preview.allItems
        val total = items.size

        val txId = UUID.randomUUID().toString()
        val txDir = File(File(store.storageDir, TX_ROOT_DIR), txId)
        val originalsDir = File(txDir, ORIGINALS_DIR)
        val sidecarsDir = File(txDir, SIDECARS_DIR)
        val markersDir = File(txDir, MARKERS_DIR)
        val vehiclesDir = File(txDir, VEHICLES_DIR)
        val manifestFile = File(txDir, MANIFEST_FILE)
        val manifest = RestoreTransactionManifest(txId = txId, phase = RestoreTransactionPhase.PREPARING)

        var importedCount = 0
        var overwrittenCount = 0
        var importedAsCopyCount = 0
        var skippedDuplicateCount = 0
        var skippedConflictCount = 0
        var skippedDeletedCount = 0
        var failedCount = 0
        val importedIds = mutableListOf<String>()
        val outcomes = mutableListOf<BackupRestoreItemOutcome>()
        val errors = mutableListOf<String>()
        var txInitialized = false

        fun persistManifest() {
            manifest.updatedAt = System.currentTimeMillis() / 1000.0
            val json = encodeManifest(manifest)
            fs.writeAtomic(json.toByteArray(Charsets.UTF_8), manifestFile, fileProtection = true)
        }

        fun initTxDir() {
            if (txInitialized) return
            fs.createDirectory(txDir, fileProtection = true)
            // Group 2: Persist manifest.json FIRST before creating any subdirectories so an ENOSPC/crash
            // during init NEVER leaves a non-empty manifest-less directory that permanently blocks sync!
            persistManifest()
            fs.createDirectory(originalsDir, fileProtection = true)
            fs.createDirectory(sidecarsDir, fileProtection = true)
            fs.createDirectory(markersDir, fileProtection = true)
            fs.createDirectory(vehiclesDir, fileProtection = true)
            txInitialized = true
        }

        fun performRollback(triggerError: String): Pair<Boolean, Boolean> {
            var hadError = false
            if (txInitialized) {
                manifest.phase = RestoreTransactionPhase.ROLLING_BACK
                manifest.lastError = triggerError
                runCatching { persistManifest() }.onFailure {
                    hadError = true
                    errors.add("写入回滚 manifest 失败：${it.message}")
                }
            }

            // 1. Roll back trips (ONLY those that have a recorded snapshot in manifest.tripSnapshots!)
            for ((tid, snap) in manifest.tripSnapshots.entries.toList().reversed()) {
                val res = rollbackSingleTrip(tid, snap, originalsDir, store, fs)
                if (res != null) {
                    hadError = true
                    errors.add(res)
                }
            }

            // 2. Roll back sidecars
            if (sidecarStore != null) {
                for ((tid, snap) in manifest.sidecarSnapshots.entries.toList().reversed()) {
                    val res = rollbackSingleSidecar(tid, snap, sidecarsDir, sidecarStore, fs)
                    if (res != null) {
                        hadError = true
                        errors.add(res)
                    }
                }
            }

            // 3. Roll back manual markers
            if (manualMarkerStore != null) {
                for ((mkId, snap) in manifest.markerSnapshots.entries.toList().reversed()) {
                    val res = rollbackSingleMarker(mkId, snap, markersDir, manualMarkerStore, fs, faultInjector)
                    if (res != null) {
                        hadError = true
                        errors.add(res)
                    }
                }
            }

            // 4. Roll back vehicle profiles
            if (vehicleProfileStore != null) {
                for ((vid, snap) in manifest.vehicleSnapshots.entries.toList().reversed()) {
                    val res = rollbackSingleVehicle(vid, snap, vehiclesDir, vehicleProfileStore, fs)
                    if (res != null) {
                        hadError = true
                        errors.add(res)
                    }
                }
            }

            if (txInitialized) {
                if (!hadError) {
                    manifest.phase = RestoreTransactionPhase.ROLLED_BACK
                    runCatching {
                        persistManifest()
                        fs.removeItem(txDir)
                    }
                    BackupRestoreSyncGate.clearTransactionBlocked(store.storageDir, txId)
                } else {
                    manifest.phase = RestoreTransactionPhase.ROLLBACK_INCOMPLETE
                    manifest.lastError = triggerError
                    runCatching { persistManifest() }
                    BackupRestoreSyncGate.markTransactionBlocked(store.storageDir, txId, triggerError)
                }
            }
            return Pair(true, hadError)
        }

        data class PreparedAction(
            val index: Int,
            val item: BackupPreviewItem,
            val decision: BackupConflictDecision,
            val targetTripId: String,
            val isNewCopyOrRestoredDeleted: Boolean,
            val expectedExistedBefore: Boolean,
            val expectedPreWriteDigest: String?
        )

        val actions = mutableListOf<PreparedAction>()
        for ((idx, item) in items.withIndex()) {
            if (item.category == BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED || item.trip == null) {
                failedCount += 1
                val msg = item.reason ?: "损坏或不支持的记录"
                errors.add("跳过损坏条目(${item.id}): $msg")
                outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_CORRUPTED, msg))
                continue
            }

            val sourceTrip = item.trip
            val decision = resolveDecision(item, plan)
            if (decision == BackupConflictDecision.SKIP) {
                when (item.category) {
                    BackupPreviewCategory.EXACT_DUPLICATE, BackupPreviewCategory.SUSPECTED_DUPLICATE -> {
                        skippedDuplicateCount += 1
                        outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_DUPLICATE, item.reason))
                    }
                    BackupPreviewCategory.ID_CONFLICT -> {
                        skippedConflictCount += 1
                        outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_CONFLICT, item.reason))
                    }
                    BackupPreviewCategory.DELETED_LOCALLY -> {
                        skippedDeletedCount += 1
                        outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_DELETED, item.reason))
                    }
                    else -> {
                        skippedConflictCount += 1
                        outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_CONFLICT, "用户策略跳过"))
                    }
                }
                continue
            }

            // Anti-TOCTOU re-verification inside critical section (checks local tombstones + current scope pending/confirmed deletions)
            val previewSnap = preview.localSnapshotsByTripId[item.id]
            val currentFormal = store.findValidFormalTrip(item.id)
            val currentTomb = readEffectiveDeletionExists(
                sessionId = item.id,
                storageDir = store.storageDir,
                fs = fs,
                outboxStore = outboxStore,
                activeSyncScopeId = activeSyncScopeId
            )
            if (currentFormal is TripFileReadOutcome.IOFailure || currentFormal is TripFileReadOutcome.Corrupted || currentTomb == null) {
                failedCount += 1
                val msg = "执行前复核本地状态失败(${item.id})"
                errors.add(msg)
                outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.FAILED, msg))
                continue
            }

            val localNow = (currentFormal as? TripFileReadOutcome.Valid)?.value
            val hasTombstoneNow = currentTomb

            when (decision) {
                BackupConflictDecision.IMPORT_AS_NEW_ONLY -> {
                    if (hasTombstoneNow) {
                        skippedDeletedCount += 1
                        val msg = "预览后本地已新增删除标记，已阻止复活(${item.id})"
                        errors.add(msg)
                        outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_DELETED, msg))
                        continue
                    }
                    if (localNow != null) {
                        if (computeTripFullDigest(localNow) == computeTripFullDigest(sourceTrip)) {
                            skippedDuplicateCount += 1
                            outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_DUPLICATE, "本地已存在相同记录"))
                        } else {
                            skippedConflictCount += 1
                            val msg = "预览后本地出现同 ID 不同内容记录，拒绝静默覆盖(${item.id})"
                            errors.add(msg)
                            outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_CONFLICT, msg))
                        }
                        continue
                    }
                    actions.add(
                        PreparedAction(
                            index = idx,
                            item = item,
                            decision = decision,
                            targetTripId = sourceTrip.id,
                            isNewCopyOrRestoredDeleted = false,
                            expectedExistedBefore = false,
                            expectedPreWriteDigest = null
                        )
                    )
                }

                BackupConflictDecision.OVERWRITE_LOCAL -> {
                    val pinnedDigest: String?
                    val pinnedExisted: Boolean
                    if (previewSnap != null && previewSnap.existed) {
                        if (localNow == null || computeTripFullDigest(localNow) != previewSnap.fullDigest) {
                            skippedConflictCount += 1
                            val msg = "预览后本地记录已发生变化，拒绝覆盖，请重新预览(${item.id})"
                            errors.add(msg)
                            outcomes.add(BackupRestoreItemOutcome(item.id, null, BackupRestoreItemOutcomeStatus.SKIPPED_CONFLICT, msg))
                            continue
                        }
                        pinnedExisted = true
                        pinnedDigest = previewSnap.fullDigest
                    } else if (localNow != null) {
                        pinnedExisted = true
                        pinnedDigest = computeTripFullDigest(localNow)
                    } else {
                        pinnedExisted = false
                        pinnedDigest = null
                    }
                    actions.add(
                        PreparedAction(
                            index = idx,
                            item = item,
                            decision = decision,
                            targetTripId = sourceTrip.id,
                            isNewCopyOrRestoredDeleted = false,
                            expectedExistedBefore = pinnedExisted,
                            expectedPreWriteDigest = pinnedDigest
                        )
                    )
                }

                BackupConflictDecision.IMPORT_AS_NEW_COPY,
                BackupConflictDecision.RESTORE_IGNORING_LOCAL_DELETION -> {
                    // Allocate deterministic new UUID BEFORE first mutation & preserve original ID's tombstone.
                    val newId = UUID.randomUUID().toString()
                    manifest.allocatedTargetIdBySourceId[sourceTrip.id] = newId
                    actions.add(
                        PreparedAction(
                            index = idx,
                            item = item,
                            decision = decision,
                            targetTripId = newId,
                            isNewCopyOrRestoredDeleted = true,
                            expectedExistedBefore = false,
                            expectedPreWriteDigest = null
                        )
                    )
                }

                BackupConflictDecision.SKIP -> Unit
            }
        }

        val hasVehicleProfilesToRestore = vehicleProfileStore != null && preview.vehicleProfilesInBackup.isNotEmpty()
        if (actions.isEmpty() && !hasVehicleProfilesToRestore) {
            return BackupRestoreExecutionReport(
                importedCount = importedCount, overwrittenCount = overwrittenCount,
                importedAsCopyCount = importedAsCopyCount, skippedDuplicateCount = skippedDuplicateCount,
                skippedConflictCount = skippedConflictCount, skippedDeletedCount = skippedDeletedCount,
                failedCount = failedCount, importedIds = importedIds, itemOutcomes = outcomes,
                errors = errors, committed = true, rolledBack = false, txId = null
            )
        }

        manifest.plannedTripIds.addAll(actions.map { it.targetTripId })
        try {
            initTxDir()
            manifest.phase = RestoreTransactionPhase.APPLYING
            persistManifest()
        } catch (t: Throwable) {
            val msg = "初始化恢复事务目录失败：${t.message ?: t.javaClass.simpleName}"
            errors.add(msg)
            failedCount += actions.size
            return BackupRestoreExecutionReport(
                importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                skippedDuplicateCount = skippedDuplicateCount, skippedConflictCount = skippedConflictCount,
                skippedDeletedCount = skippedDeletedCount, failedCount = failedCount,
                importedIds = emptyList(), itemOutcomes = outcomes, errors = errors,
                committed = false, rolledBack = false, txId = txId
            )
        }

        // Execute planned mutations
        for ((actionIdx, action) in actions.withIndex()) {
            val sourceTrip = action.item.trip!!
            val targetTrip = if (action.isNewCopyOrRestoredDeleted) {
                cloneTripWithNewId(sourceTrip, action.targetTripId)
            } else {
                sourceTrip
            }
            val targetId = targetTrip.id
            var isOverwrite = false

            // 1. Per-item re-verification right before writing (prevents multi-item TOCTOU between A and B!)
            //    Strictly honors pinned expectedExistedBefore & expectedPreWriteDigest; NEVER downgrades overwrite to create!
            try {
                if (!action.isNewCopyOrRestoredDeleted) {
                    val deletedNow = readEffectiveDeletionExists(
                        sessionId = targetId,
                        storageDir = store.storageDir,
                        fs = fs,
                        outboxStore = outboxStore,
                        activeSyncScopeId = activeSyncScopeId
                    )
                    if (deletedNow == null) {
                        throw TripPersistenceError.IOFailed("写前复核删除状态失败($targetId)，已中止恢复并回滚")
                    }
                    if (deletedNow) {
                        throw TripPersistenceError.IOFailed("写前检测到删除证据已新增($targetId)，拒绝复活并回滚")
                    }
                }

                val existingOutcome = store.findValidFormalTrip(targetId)
                if (existingOutcome is TripFileReadOutcome.IOFailure) {
                    throw existingOutcome.error
                }
                if (existingOutcome is TripFileReadOutcome.Corrupted) {
                    throw TripPersistenceError.IOFailed("目标行程文件已损坏，拒绝覆盖($targetId)：${existingOutcome.reason}")
                }
                val existingLocal = (existingOutcome as? TripFileReadOutcome.Valid)?.value
                val expectedPreDigest: String?
                if (action.expectedExistedBefore) {
                    // Pinned overwrite: MUST still exist with EXACT preview-approved digest — NEVER downgrade to saveIfNotExists!
                    if (existingLocal == null) {
                        throw TripPersistenceError.IOFailed("覆盖写前检测到本地行程已被并发删除($targetId)，拒绝复活并回滚")
                    }
                    val actualDigest = computeTripFullDigest(existingLocal)
                    val pinnedDigest = action.expectedPreWriteDigest
                        ?: throw TripPersistenceError.IOFailed("覆盖写前缺少预期摘要($targetId)")
                    if (actualDigest != pinnedDigest) {
                        throw TripPersistenceError.IOFailed("覆盖写前检测到本地行程已被并发修改($targetId)，拒绝覆盖并回滚")
                    }
                    isOverwrite = true
                    expectedPreDigest = pinnedDigest
                    val snapName = "trip_${sanitizeFileComponent(targetId)}.json"
                    val snapBytes = TripJsonCodec.encodeRecordedTrip(existingLocal).toByteArray(Charsets.UTF_8)
                    fs.writeAtomic(snapBytes, File(originalsDir, snapName), fileProtection = true)
                    manifest.tripSnapshots[targetId] = RestoreEntitySnapshot(
                        entityId = targetId,
                        existedBefore = true,
                        snapshotFileName = snapName,
                        preWriteDigest = expectedPreDigest,
                        postWriteDigest = computeTripFullDigest(targetTrip)
                    )
                } else {
                    if (existingLocal != null) {
                        throw TripPersistenceError.IOFailed("写前检测到同 ID 行程已并发存在，拒绝静默覆盖($targetId)")
                    }
                    expectedPreDigest = null
                    manifest.tripSnapshots[targetId] = RestoreEntitySnapshot(
                        entityId = targetId,
                        existedBefore = false,
                        snapshotFileName = null,
                        preWriteDigest = null,
                        postWriteDigest = computeTripFullDigest(targetTrip)
                    )
                }
                persistManifest()

                faultInjector?.onBeforeTripSave?.invoke(targetId, isOverwrite)
                val casWriteRes = if (action.expectedExistedBefore) {
                    store.saveIfMatchingLocalDigest(
                        trip = targetTrip,
                        expectedLocalDigest = expectedPreDigest!!,
                        bypassMinimumDistance = true,
                        notifySyncHooks = false
                    )
                } else {
                    store.saveIfNotExists(
                        trip = targetTrip,
                        bypassMinimumDistance = true,
                        notifySyncHooks = false
                    )
                }
                if (casWriteRes.isFailure) {
                    manifest.tripSnapshots.remove(targetId)
                    runCatching { persistManifest() }
                    casWriteRes.getOrThrow()
                }
                committedTripsOut.add(targetTrip)
                faultInjector?.onAfterTripSave?.invoke(targetId, actionIdx)
            } catch (t: Throwable) {
                val msg = "写入行程失败($targetId)：${t.message ?: t.javaClass.simpleName}"
                errors.add(msg)
                failedCount += 1
                outcomes.add(BackupRestoreItemOutcome(action.item.id, null, BackupRestoreItemOutcomeStatus.FAILED, msg))
                val (rb, rbInc) = performRollback(msg)
                return BackupRestoreExecutionReport(
                    importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                    skippedDuplicateCount = skippedDuplicateCount, skippedConflictCount = skippedConflictCount,
                    skippedDeletedCount = skippedDeletedCount, failedCount = failedCount,
                    importedIds = emptyList(), itemOutcomes = outcomes, errors = errors,
                    committed = false, rolledBack = rb, rollbackIncomplete = rbInc, txId = txId
                )
            }

            // 2. Restore sidecar metadata
            val incomingSc = action.item.sidecar
            if (sidecarStore != null && incomingSc != null) {
                try {
                    val prev = sidecarStore.rawMetadata(targetId)
                    val merged = if (isOverwrite || prev == null) incomingSc else mergeSidecar(prev, incomingSc)
                    if (!manifest.sidecarSnapshots.containsKey(targetId)) {
                        if (prev != null) {
                            val snapName = "sc_${sanitizeFileComponent(targetId)}.json"
                            fs.writeAtomic(encodeSidecar(prev).toByteArray(Charsets.UTF_8), File(sidecarsDir, snapName), fileProtection = true)
                            manifest.sidecarSnapshots[targetId] = RestoreEntitySnapshot(
                                entityId = targetId,
                                existedBefore = true,
                                snapshotFileName = snapName,
                                preWriteDigest = computeSidecarFullDigest(prev),
                                postWriteDigest = computeSidecarFullDigest(merged)
                            )
                        } else {
                            manifest.sidecarSnapshots[targetId] = RestoreEntitySnapshot(
                                entityId = targetId,
                                existedBefore = false,
                                snapshotFileName = null,
                                preWriteDigest = null,
                                postWriteDigest = computeSidecarFullDigest(merged)
                            )
                        }
                        persistManifest()
                    }
                    val expectedScDigest = prev?.let { computeSidecarFullDigest(it) }
                    val scWritten = sidecarStore.compareAndSetMetadata(
                        tripId = targetId,
                        expectedDigest = expectedScDigest,
                        newMetadata = merged
                    )
                    if (!scWritten) {
                        throw TripPersistenceError.IOFailed("Sidecar 写前发生并发修改($targetId)，已中止恢复并回滚")
                    }
                } catch (t: Throwable) {
                    val msg = "恢复 Sidecar 失败($targetId)：${t.message ?: t.javaClass.simpleName}"
                    errors.add(msg)
                    failedCount += 1
                    val (rb, rbInc) = performRollback(msg)
                    return BackupRestoreExecutionReport(
                        importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                        skippedDuplicateCount = skippedDuplicateCount, skippedConflictCount = skippedConflictCount,
                        skippedDeletedCount = skippedDeletedCount, failedCount = failedCount,
                        importedIds = emptyList(), itemOutcomes = outcomes, errors = errors,
                        committed = false, rolledBack = rb, rollbackIncomplete = rbInc, txId = txId
                    )
                }
            }

            // 3. Restore manual markers (lock-protected CAS, never steal another trip's marker on default-new)
            if (manualMarkerStore != null && action.item.manualMarkers.isNotEmpty()) {
                val remapped = action.item.manualMarkers.map { m ->
                    if (action.isNewCopyOrRestoredDeleted) {
                        m.copy(id = UUID.randomUUID().toString(), tripId = targetId, rideSessionId = null)
                    } else {
                        m.copy(tripId = targetId)
                    }
                }
                try {
                    val existingMap = manualMarkerStore.allMarkers().associateBy { it.id }
                    val markersToWrite = mutableListOf<Pair<TripManualMarker, String?>>()
                    for (m in remapped) {
                        val prev = existingMap[m.id]
                        // Group 1: NEVER steal a live/unassigned marker (`tripId == null`) OR a marker owned by another trip
                        // (`tripId != targetId`), EVEN during OVERWRITE_LOCAL! Preserve existing marker and surface visible conflict.
                        if (prev != null && prev.tripId != targetId) {
                            val ownerDesc = prev.tripId ?: "实时/未归属打点"
                            errors.add("跳过同 ID 冲突打点(${m.id})：已被「$ownerDesc」占用，已保留原打点")
                            continue
                        }
                        val prevDigest = prev?.let { computeMarkerFullDigest(it) }
                        if (!manifest.markerSnapshots.containsKey(m.id)) {
                            if (prev != null) {
                                val snapName = "mk_${sanitizeFileComponent(m.id)}.json"
                                fs.writeAtomic(encodeMarker(prev).toByteArray(Charsets.UTF_8), File(markersDir, snapName), fileProtection = true)
                                manifest.markerSnapshots[m.id] = RestoreEntitySnapshot(
                                    entityId = m.id,
                                    existedBefore = true,
                                    snapshotFileName = snapName,
                                    preWriteDigest = prevDigest,
                                    postWriteDigest = computeMarkerFullDigest(m)
                                )
                            } else {
                                manifest.markerSnapshots[m.id] = RestoreEntitySnapshot(
                                    entityId = m.id,
                                    existedBefore = false,
                                    snapshotFileName = null,
                                    preWriteDigest = null,
                                    postWriteDigest = computeMarkerFullDigest(m)
                                )
                            }
                        }
                        markersToWrite.add(m to prevDigest)
                    }
                    persistManifest()
                    for ((m, expectedDigest) in markersToWrite) {
                        val ok = manualMarkerStore.compareAndSetMarker(
                            markerId = m.id,
                            expectedDigest = expectedDigest,
                            newMarker = m,
                            digestFn = ::computeMarkerFullDigest
                        ).getOrThrow()
                        if (!ok) {
                            throw TripPersistenceError.IOFailed("手动打点写前发生并发修改(${m.id})，已中止恢复并回滚")
                        }
                    }
                } catch (t: Throwable) {
                    val msg = "恢复手动打点失败($targetId)：${t.message ?: t.javaClass.simpleName}"
                    errors.add(msg)
                    failedCount += 1
                    val (rb, rbInc) = performRollback(msg)
                    return BackupRestoreExecutionReport(
                        importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                        skippedDuplicateCount = skippedDuplicateCount, skippedConflictCount = skippedConflictCount,
                        skippedDeletedCount = skippedDeletedCount, failedCount = failedCount,
                        importedIds = emptyList(), itemOutcomes = outcomes, errors = errors,
                        committed = false, rolledBack = rb, rollbackIncomplete = rbInc, txId = txId
                    )
                }
            }

            // Simulated hard process crash (leaves manifest in APPLYING state on disk without running inline rollback)
            if (faultInjector?.onSimulateCrashAfterItemIndex == actionIdx) {
                BackupRestoreSyncGate.markTransactionBlocked(store.storageDir, txId, "恢复进程中断，等待启动恢复")
                return BackupRestoreExecutionReport(
                    importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                    skippedDuplicateCount = skippedDuplicateCount, skippedConflictCount = skippedConflictCount,
                    skippedDeletedCount = skippedDeletedCount, failedCount = failedCount + 1,
                    importedIds = emptyList(), itemOutcomes = outcomes,
                    errors = errors + "模拟进程中断（已保留 RestoreTransactions/$txId 供启动恢复）",
                    committed = false, rolledBack = false, txId = txId
                )
            }

            importedIds.add(targetId)
            when {
                action.decision == BackupConflictDecision.RESTORE_IGNORING_LOCAL_DELETION -> {
                    importedAsCopyCount += 1
                    outcomes.add(BackupRestoreItemOutcome(action.item.id, targetId, BackupRestoreItemOutcomeStatus.RESTORED_DELETED_AS_NEW))
                }
                action.isNewCopyOrRestoredDeleted -> {
                    importedAsCopyCount += 1
                    outcomes.add(BackupRestoreItemOutcome(action.item.id, targetId, BackupRestoreItemOutcomeStatus.IMPORTED_AS_COPY))
                }
                isOverwrite -> {
                    overwrittenCount += 1
                    outcomes.add(BackupRestoreItemOutcome(action.item.id, targetId, BackupRestoreItemOutcomeStatus.OVERWRITTEN_LOCAL))
                }
                else -> {
                    importedCount += 1
                    outcomes.add(BackupRestoreItemOutcome(action.item.id, targetId, BackupRestoreItemOutcomeStatus.IMPORTED_NEW))
                }
            }

            onProgress?.invoke(BackupRestoreProgress(action.index + 1, total, action.item.id))
        }

        // 4. Restore vehicle profiles
        if (vehicleProfileStore != null && preview.vehicleProfilesInBackup.isNotEmpty()) {
            for ((vid, label) in preview.vehicleProfilesInBackup) {
                try {
                    val prev = vehicleProfileStore.rawProfile(vid)
                    if (!manifest.vehicleSnapshots.containsKey(vid)) {
                        if (prev != null) {
                            val snapName = "veh_${sanitizeFileComponent(vid)}.txt"
                            fs.writeAtomic(prev.toByteArray(Charsets.UTF_8), File(vehiclesDir, snapName), fileProtection = true)
                            manifest.vehicleSnapshots[vid] = RestoreEntitySnapshot(
                                entityId = vid,
                                existedBefore = true,
                                snapshotFileName = snapName,
                                preWriteDigest = computeVehicleProfileFullDigest(vid, prev),
                                postWriteDigest = computeVehicleProfileFullDigest(vid, label)
                            )
                        } else {
                            manifest.vehicleSnapshots[vid] = RestoreEntitySnapshot(
                                entityId = vid,
                                existedBefore = false,
                                snapshotFileName = null,
                                preWriteDigest = null,
                                postWriteDigest = computeVehicleProfileFullDigest(vid, label)
                            )
                        }
                        persistManifest()
                    }
                    val vehWritten = vehicleProfileStore.compareAndSetProfile(
                        vehicleId = vid,
                        expectedLabel = prev,
                        newLabel = label
                    )
                    if (!vehWritten) {
                        throw TripPersistenceError.IOFailed("车辆档案写前发生并发修改($vid)，已中止恢复并回滚")
                    }
                } catch (t: Throwable) {
                    val msg = "恢复车辆档案失败($vid)：${t.message ?: t.javaClass.simpleName}"
                    errors.add(msg)
                    failedCount += 1
                    val (rb, rbInc) = performRollback(msg)
                    return BackupRestoreExecutionReport(
                        importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                        skippedDuplicateCount = skippedDuplicateCount, skippedConflictCount = skippedConflictCount,
                        skippedDeletedCount = skippedDeletedCount, failedCount = failedCount,
                        importedIds = emptyList(), itemOutcomes = outcomes, errors = errors,
                        committed = false, rolledBack = rb, rollbackIncomplete = rbInc, txId = txId
                    )
                }
            }
        }

        // 5. Separated `.committed` persist vs cleanup!
        //    If persisting `.committed` fails, NEVER report success: roll back or enter BLOCKED.
        manifest.phase = RestoreTransactionPhase.COMMITTED
        try {
            faultInjector?.onBeforeCommitPersist?.invoke(txId)
            persistManifest()
        } catch (t: Throwable) {
            val msg = "提交确认（.committed）写盘失败：${t.message ?: t.javaClass.simpleName}"
            errors.add(msg)
            failedCount += 1
            val (rb, rbInc) = performRollback(msg)
            return BackupRestoreExecutionReport(
                importedCount = 0, overwrittenCount = 0, importedAsCopyCount = 0,
                skippedDuplicateCount = skippedDuplicateCount, skippedConflictCount = skippedConflictCount,
                skippedDeletedCount = skippedDeletedCount, failedCount = failedCount,
                importedIds = emptyList(), itemOutcomes = outcomes, errors = errors,
                committed = false, rolledBack = rb, rollbackIncomplete = rbInc, txId = txId
            )
        }

        // Commit is durable; directory cleanup failure is harmless because startup recovery only removes COMMITTED dirs.
        runCatching { fs.removeItem(txDir) }
        BackupRestoreSyncGate.clearTransactionBlocked(store.storageDir, txId)

        return BackupRestoreExecutionReport(
            importedCount = importedCount,
            overwrittenCount = overwrittenCount,
            importedAsCopyCount = importedAsCopyCount,
            skippedDuplicateCount = skippedDuplicateCount,
            skippedConflictCount = skippedConflictCount,
            skippedDeletedCount = skippedDeletedCount,
            failedCount = failedCount,
            importedIds = importedIds,
            itemOutcomes = outcomes,
            errors = errors,
            committed = true,
            rolledBack = false,
            txId = txId
        )
    }

    // MARK: - Startup Transaction Recovery

    fun performStartupRecovery(
        store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore? = null,
        manualMarkerStore: TripManualMarkerStore? = null,
        vehicleProfileStore: VehicleProfileBackupAdapter? = null,
        faultInjector: BackupRestoreFaultInjector? = null
    ): RestoreStartupRecoveryReport {
        val lease = BackupRestoreSyncGate.tryAcquireRestore(store.storageDir, isStartupRecovery = true)
            ?: return RestoreStartupRecoveryReport(errors = listOf("云同步进行中，暂缓执行恢复事务启动清理"))

        executionLock.lock()
        try {
            return performStartupRecoveryLocked(store, sidecarStore, manualMarkerStore, vehicleProfileStore, faultInjector)
        } finally {
            executionLock.unlock()
            lease.close()
        }
    }

    private fun performStartupRecoveryLocked(
        store: TripRecorderStore,
        sidecarStore: RideTripSidecarStore?,
        manualMarkerStore: TripManualMarkerStore?,
        vehicleProfileStore: VehicleProfileBackupAdapter?,
        faultInjector: BackupRestoreFaultInjector?
    ): RestoreStartupRecoveryReport {
        val fs = store.underlyingFileSystem
        val txRoot = File(store.storageDir, TX_ROOT_DIR)
        if (!fs.fileExists(txRoot)) return RestoreStartupRecoveryReport()

        val dirs = runCatching { fs.contentsOfDirectory(txRoot) }.getOrElse {
            return RestoreStartupRecoveryReport(errors = listOf("读取 RestoreTransactions 目录失败：${it.message}"))
        }

        val recovered = mutableListOf<String>()
        val blocked = mutableListOf<String>()
        val errors = mutableListOf<String>()

        val knownEmptySubdirs = setOf(ORIGINALS_DIR, SIDECARS_DIR, MARKERS_DIR, VEHICLES_DIR)
        for (txDir in dirs) {
            if (!txDir.isDirectory) continue
            val manifestFile = File(txDir, MANIFEST_FILE)
            if (!fs.fileExists(manifestFile)) {
                val sub = runCatching { fs.contentsOfDirectory(txDir) }.getOrNull()
                val onlyKnownEmptyDirs = sub != null && sub.all { entry ->
                    entry.isDirectory && entry.name in knownEmptySubdirs &&
                        (runCatching { fs.contentsOfDirectory(entry) }.getOrNull()?.isEmpty() == true)
                }
                if (onlyKnownEmptyDirs) {
                    runCatching { fs.removeItem(txDir) }
                    BackupRestoreSyncGate.clearTransactionBlocked(store.storageDir, txDir.name)
                } else {
                    blocked.add(txDir.name)
                    errors.add("发现缺少 manifest 且包含数据或不可读的异常事务目录(${txDir.name})，已保留现场并阻塞同步")
                    BackupRestoreSyncGate.markTransactionBlocked(store.storageDir, txDir.name, "缺少 manifest")
                }
                continue
            }

            val manifest = runCatching {
                decodeManifest(String(fs.readData(manifestFile), Charsets.UTF_8))
            }.getOrNull()
            if (manifest == null) {
                blocked.add(txDir.name)
                errors.add("恢复事务 manifest 损坏(${txDir.name})")
                BackupRestoreSyncGate.markTransactionBlocked(store.storageDir, txDir.name, "manifest 损坏")
                continue
            }

            if (manifest.phase == RestoreTransactionPhase.COMMITTED || manifest.phase == RestoreTransactionPhase.ROLLED_BACK) {
                // Already finalized: cleanup failure must NOT block cloud sync or future restores.
                runCatching { fs.removeItem(txDir) }
                BackupRestoreSyncGate.clearTransactionBlocked(store.storageDir, manifest.txId)
                recovered.add(manifest.txId)
                continue
            }

            val originalsDir = File(txDir, ORIGINALS_DIR)
            val sidecarsDir = File(txDir, SIDECARS_DIR)
            val markersDir = File(txDir, MARKERS_DIR)
            val vehiclesDir = File(txDir, VEHICLES_DIR)
            var hadError = false

            // NOTE: Strictly iterate ONLY manifest.tripSnapshots — NEVER manifest.plannedTripIds —
            // so untouched original trips are NEVER mistakenly deleted!
            for ((tid, snap) in manifest.tripSnapshots.entries.toList().reversed()) {
                val err = rollbackSingleTrip(tid, snap, originalsDir, store, fs)
                if (err != null) {
                    hadError = true
                    errors.add(err)
                }
            }

            if (manifest.sidecarSnapshots.isNotEmpty()) {
                if (sidecarStore == null) {
                    hadError = true
                    errors.add("启动恢复缺少 sidecarStore(${manifest.txId})")
                } else {
                    for ((tid, snap) in manifest.sidecarSnapshots.entries.toList().reversed()) {
                        val err = rollbackSingleSidecar(tid, snap, sidecarsDir, sidecarStore, fs)
                        if (err != null) {
                            hadError = true
                            errors.add(err)
                        }
                    }
                }
            }

            if (manifest.markerSnapshots.isNotEmpty()) {
                if (manualMarkerStore == null) {
                    hadError = true
                    errors.add("启动恢复缺少 manualMarkerStore(${manifest.txId})")
                } else {
                    for ((mkId, snap) in manifest.markerSnapshots.entries.toList().reversed()) {
                        val err = rollbackSingleMarker(mkId, snap, markersDir, manualMarkerStore, fs, faultInjector)
                        if (err != null) {
                            hadError = true
                            errors.add(err)
                        }
                    }
                }
            }

            if (manifest.vehicleSnapshots.isNotEmpty()) {
                if (vehicleProfileStore == null) {
                    hadError = true
                    errors.add("启动恢复缺少 vehicleProfileStore(${manifest.txId})")
                } else {
                    for ((vid, snap) in manifest.vehicleSnapshots.entries.toList().reversed()) {
                        val err = rollbackSingleVehicle(vid, snap, vehiclesDir, vehicleProfileStore, fs)
                        if (err != null) {
                            hadError = true
                            errors.add(err)
                        }
                    }
                }
            }

            if (hadError) {
                manifest.phase = RestoreTransactionPhase.BLOCKED
                manifest.updatedAt = System.currentTimeMillis() / 1000.0
                runCatching { fs.writeAtomic(encodeManifest(manifest).toByteArray(Charsets.UTF_8), manifestFile, fileProtection = true) }
                BackupRestoreSyncGate.markTransactionBlocked(store.storageDir, manifest.txId, errors.lastOrNull() ?: "回滚未完成")
                blocked.add(manifest.txId)
            } else {
                manifest.phase = RestoreTransactionPhase.ROLLED_BACK
                manifest.updatedAt = System.currentTimeMillis() / 1000.0
                runCatching {
                    fs.writeAtomic(encodeManifest(manifest).toByteArray(Charsets.UTF_8), manifestFile, fileProtection = true)
                    fs.removeItem(txDir)
                }
                BackupRestoreSyncGate.clearTransactionBlocked(store.storageDir, manifest.txId)
                recovered.add(manifest.txId)
            }
        }

        return RestoreStartupRecoveryReport(recovered, blocked, errors)
    }

    // MARK: - Digest-Guarded Single-Entity Rollback Helpers

    private fun rollbackSingleTrip(
        tripId: String,
        snap: RestoreEntitySnapshot,
        originalsDir: File,
        store: TripRecorderStore,
        fs: TripFileSystem
    ): String? {
        return try {
            val currentTrip = when (val outcome = store.findValidFormalTrip(tripId)) {
                is TripFileReadOutcome.IOFailure ->
                    return "行程回滚受阻($tripId)：读取失败（${outcome.error.userFacingMessage}），已保留现场"
                is TripFileReadOutcome.Corrupted ->
                    return "行程回滚受阻($tripId)：当前文件损坏（${outcome.reason}），已保留现场"
                is TripFileReadOutcome.NotFound -> null
                is TripFileReadOutcome.Valid -> outcome.value
            }
            val currentDigest = currentTrip?.let { computeTripFullDigest(it) }

            // Already in original state -> no-op
            if (snap.existedBefore && currentDigest != null && currentDigest == snap.preWriteDigest) {
                return null
            }
            if (!snap.existedBefore && currentTrip == null) {
                return null
            }
            // External user deleted an overwritten trip -> MUST NOT resurrect!
            if (snap.existedBefore && currentTrip == null) {
                return "行程回滚拒绝($tripId)：检测到事务外删除，拒绝复活已删除行程"
            }
            // Legacy snapshot missing postWriteDigest & NOT already in original state -> refuse overwrite!
            val expectedPostDigest = snap.postWriteDigest
                ?: return "行程回滚拒绝($tripId)：快照缺少写后摘要且当前非原状态，已保留现场"
            // External concurrent edit detected -> refuse overwrite!
            if (currentDigest != expectedPostDigest) {
                return "行程回滚拒绝($tripId)：检测到事务外并发修改，已保留用户最新数据"
            }

            if (snap.existedBefore) {
                val fileName = snap.snapshotFileName ?: return "行程回滚失败($tripId)：缺少快照文件名"
                val raw = fs.readData(File(originalsDir, fileName))
                val original = TripRecorderStore.decodeValidTrip(raw, expectedSessionId = tripId)
                    ?: return "行程回滚失败($tripId)：原快照损坏或 ID 不匹配"
                if (snap.preWriteDigest != null && computeTripFullDigest(original) != snap.preWriteDigest) {
                    return "行程回滚失败($tripId)：原快照内容摘要不匹配"
                }
                store.saveIfMatchingLocalDigest(
                    trip = original,
                    expectedLocalDigest = expectedPostDigest,
                    bypassMinimumDistance = true,
                    notifySyncHooks = false
                ).getOrThrow()
            } else {
                store.deleteIfMatchingLocalDigest(
                    tripId = tripId,
                    expectedLocalDigest = expectedPostDigest,
                    notifySyncHooks = false
                ).getOrThrow()
            }
            null
        } catch (t: Throwable) {
            "行程回滚失败($tripId)：${t.message ?: t.javaClass.simpleName}"
        }
    }

    private fun rollbackSingleSidecar(
        tripId: String,
        snap: RestoreEntitySnapshot,
        sidecarsDir: File,
        sidecarStore: RideTripSidecarStore,
        fs: TripFileSystem
    ): String? {
        return try {
            val current = sidecarStore.rawMetadata(tripId)
            val currentDigest = current?.let { computeSidecarFullDigest(it) }
            if (snap.existedBefore && currentDigest != null && currentDigest == snap.preWriteDigest) return null
            if (!snap.existedBefore && current == null) return null
            if (snap.existedBefore && current == null) {
                return "Sidecar 回滚拒绝($tripId)：检测到事务外删除"
            }
            val expectedPostDigest = snap.postWriteDigest
                ?: return "Sidecar 回滚拒绝($tripId)：快照缺少写后摘要且当前非原状态"
            if (currentDigest != expectedPostDigest) {
                return "Sidecar 回滚拒绝($tripId)：检测到事务外并发修改"
            }

            val restored: RideTripSidecarMetadata? = if (snap.existedBefore) {
                val fileName = snap.snapshotFileName ?: return "Sidecar 回滚失败($tripId)：缺少快照文件名"
                val prev = decodeSidecar(String(fs.readData(File(sidecarsDir, fileName)), Charsets.UTF_8))
                    ?: return "Sidecar 回滚失败($tripId)：原快照损坏"
                if (snap.preWriteDigest != null && computeSidecarFullDigest(prev) != snap.preWriteDigest) {
                    return "Sidecar 回滚失败($tripId)：原快照内容摘要不匹配"
                }
                prev
            } else {
                null
            }
            val ok = sidecarStore.compareAndSetMetadata(
                tripId = tripId,
                expectedDigest = expectedPostDigest,
                newMetadata = restored
            )
            if (!ok) return "Sidecar 回滚拒绝($tripId)：锁内复核发生并发修改"
            null
        } catch (t: Throwable) {
            "Sidecar 回滚失败($tripId)：${t.message ?: t.javaClass.simpleName}"
        }
    }

    private fun rollbackSingleMarker(
        markerId: String,
        snap: RestoreEntitySnapshot,
        markersDir: File,
        markerStore: TripManualMarkerStore,
        fs: TripFileSystem,
        faultInjector: BackupRestoreFaultInjector?
    ): String? {
        return try {
            val current = markerStore.allMarkers().firstOrNull { it.id == markerId }
            val currentDigest = current?.let { computeMarkerFullDigest(it) }
            if (snap.existedBefore && currentDigest != null && currentDigest == snap.preWriteDigest) return null
            if (!snap.existedBefore && current == null) return null
            if (snap.existedBefore && current == null) {
                return "手动打点回滚拒绝($markerId)：检测到事务外删除"
            }
            val expectedPostDigest = snap.postWriteDigest
                ?: return "手动打点回滚拒绝($markerId)：快照缺少写后摘要且当前非原状态"
            if (currentDigest != expectedPostDigest) {
                return "手动打点回滚拒绝($markerId)：检测到事务外并发修改"
            }

            val restored: TripManualMarker? = if (snap.existedBefore) {
                val fileName = snap.snapshotFileName ?: return "手动打点回滚失败($markerId)：缺少快照文件名"
                val prev = decodeMarker(String(fs.readData(File(markersDir, fileName)), Charsets.UTF_8))
                    ?: return "手动打点回滚失败($markerId)：原快照损坏"
                if (prev.id != markerId || (snap.preWriteDigest != null && computeMarkerFullDigest(prev) != snap.preWriteDigest)) {
                    return "手动打点回滚失败($markerId)：原快照 ID 或摘要不匹配"
                }
                prev
            } else {
                faultInjector?.onRollbackDeleteMarker?.invoke(markerId)
                null
            }
            val ok = markerStore.compareAndSetMarker(
                markerId = markerId,
                expectedDigest = expectedPostDigest,
                newMarker = restored,
                digestFn = ::computeMarkerFullDigest
            ).getOrThrow()
            if (!ok) return "手动打点回滚拒绝($markerId)：锁内复核发生并发修改"
            null
        } catch (t: Throwable) {
            "手动打点回滚失败($markerId)：${t.message ?: t.javaClass.simpleName}"
        }
    }

    private fun rollbackSingleVehicle(
        vehicleId: String,
        snap: RestoreEntitySnapshot,
        vehiclesDir: File,
        vehicleStore: VehicleProfileBackupAdapter,
        fs: TripFileSystem
    ): String? {
        return try {
            val current = vehicleStore.rawProfile(vehicleId)
            val currentDigest = current?.let { computeVehicleProfileFullDigest(vehicleId, it) }
            if (snap.existedBefore && currentDigest != null && currentDigest == snap.preWriteDigest) return null
            if (!snap.existedBefore && current == null) return null
            if (snap.existedBefore && current == null) {
                return "车辆档案回滚拒绝($vehicleId)：检测到事务外删除"
            }
            val expectedPostDigest = snap.postWriteDigest
                ?: return "车辆档案回滚拒绝($vehicleId)：快照缺少写后摘要且当前非原状态"
            if (currentDigest != expectedPostDigest) {
                return "车辆档案回滚拒绝($vehicleId)：检测到事务外并发修改"
            }

            val restored: String? = if (snap.existedBefore) {
                val fileName = snap.snapshotFileName ?: return "车辆档案回滚失败($vehicleId)：缺少快照文件名"
                val prev = String(fs.readData(File(vehiclesDir, fileName)), Charsets.UTF_8)
                if (snap.preWriteDigest != null && computeVehicleProfileFullDigest(vehicleId, prev) != snap.preWriteDigest) {
                    return "车辆档案回滚失败($vehicleId)：原快照内容摘要不匹配"
                }
                prev
            } else {
                null
            }
            val ok = vehicleStore.compareAndSetProfile(
                vehicleId = vehicleId,
                expectedLabel = current,
                newLabel = restored
            )
            if (!ok) return "车辆档案回滚拒绝($vehicleId)：锁内复核发生并发修改"
            null
        } catch (t: Throwable) {
            "车辆档案回滚失败($vehicleId)：${t.message ?: t.javaClass.simpleName}"
        }
    }

    // MARK: - Parsing (JSON / GPX / CSV)

    private data class ParsedEntry(
        val index: Int,
        val rawId: String?,
        val trip: RecordedTrip?,
        val estimatedBytes: Int,
        val errorReason: String?
    )

    private data class ParsedBackup(
        val detectedFormat: String,
        val bundleVersion: Int?,
        val exportedAt: Double?,
        val sourcePlatform: String?,
        val isVersionSupported: Boolean,
        val entries: List<ParsedEntry>,
        val deletedSessionIds: List<String>,
        val sidecars: Map<String, RideTripSidecarMetadata>,
        val manualMarkers: List<TripManualMarker>,
        val vehicleProfiles: Map<String, String>,
        val associatedDataWarnings: List<String>
    )

    @Suppress("UNCHECKED_CAST")
    private fun parseBackupData(data: ByteArray, fileName: String?): ParsedBackup {
        val rawText = runCatching { String(data, Charsets.UTF_8) }.getOrNull() ?: ""
        val trimmedPrefix = rawText.take(64).trim()
        val ext = fileName?.substringAfterLast('.', "")?.lowercase(Locale.US).orEmpty()

        // 1. JSON path (extended v2 / legacy v1 / single trip)
        if (trimmedPrefix.startsWith("{") || ext == "json") {
            val root = runCatching { MiniJson.parseObject(rawText) }.getOrNull()
            val rawTrips = root?.get("trips") as? List<Any?>
            val bundleVersion = (root?.get("bundleVersion") as? Number)?.toInt()

            if (root != null && rawTrips != null && bundleVersion != null) {
                val isSupported = bundleVersion in 1..ExtendedTripBackupBundle.MAX_SUPPORTED_BUNDLE_VERSION
                val exportedAt = (root["exportedAt"] as? Number)?.toDouble()
                val sourcePlatform = root["sourcePlatform"] as? String
                val warnings = mutableListOf<String>()

                val deletedIds = mutableListOf<String>()
                val rawDeleted = root["deletedSessionIds"]
                if (rawDeleted != null) {
                    if (rawDeleted is List<*>) {
                        for (d in rawDeleted) {
                            val s = (d as? String)?.trim()
                            if (!s.isNullOrEmpty()) deletedIds.add(s) else warnings.add("deletedSessionIds 包含非法条目")
                        }
                    } else {
                        warnings.add("deletedSessionIds 字段格式损坏")
                    }
                }

                val sidecars = LinkedHashMap<String, RideTripSidecarMetadata>()
                val rawSidecars = root["sidecars"]
                if (rawSidecars != null) {
                    if (rawSidecars is Map<*, *>) {
                        for ((k, v) in rawSidecars) {
                            val tid = k as? String ?: continue
                            val map = v as? Map<String, Any?>
                            val decoded = map?.let { mapToSidecar(it) }
                            if (decoded != null) sidecars[tid] = decoded else warnings.add("sidecars[$tid] 格式损坏")
                        }
                    } else {
                        warnings.add("sidecars 字段格式损坏")
                    }
                }

                val markers = mutableListOf<TripManualMarker>()
                val rawMarkers = root["manualMarkers"]
                if (rawMarkers != null) {
                    if (rawMarkers is List<*>) {
                        val seenIds = HashSet<String>()
                        for (item in rawMarkers) {
                            val map = item as? Map<String, Any?>
                            val m = map?.let { mapToMarker(it) }
                            if (m == null) {
                                warnings.add("manualMarkers 包含无法解析的打点")
                            } else if (!seenIds.add(m.id)) {
                                warnings.add("manualMarkers 存在重复 ID：${m.id}")
                            } else {
                                markers.add(m)
                            }
                        }
                    } else {
                        warnings.add("manualMarkers 字段格式损坏")
                    }
                }

                val vehicleProfiles = LinkedHashMap<String, String>()
                val rawProfiles = root["vehicleProfiles"]
                if (rawProfiles != null) {
                    if (rawProfiles is Map<*, *>) {
                        for ((k, v) in rawProfiles) {
                            val vid = k as? String
                            val label = v as? String
                            if (vid != null && label != null) {
                                vehicleProfiles[vid] = label
                            } else {
                                warnings.add("vehicleProfiles 包含非法映射")
                            }
                        }
                    } else {
                        warnings.add("vehicleProfiles 字段格式损坏")
                    }
                }

                val entries = ArrayList<ParsedEntry>(rawTrips.size)
                val seenTripIds = HashSet<String>()
                for ((i, elem) in rawTrips.withIndex()) {
                    // Strict defensive typing against null/number/string/boolean/array/empty object
                    val obj = elem as? Map<String, Any?>
                    if (obj == null) {
                        entries.add(ParsedEntry(i, "corrupted-$i", null, 0, "第 ${i + 1} 条行程不是合法 JSON 对象"))
                        continue
                    }
                    val elemJson = runCatching { MiniJson.stringify(obj) }.getOrNull()
                    val elemBytes = elemJson?.toByteArray(Charsets.UTF_8)
                    val summaryMap = obj["summary"] as? Map<String, Any?>
                    val rawId = (summaryMap?.get("id") as? String) ?: (obj["id"] as? String)
                    val decoded = elemBytes?.let { TripRecorderStore.decodeValidTrip(it) }
                    if (decoded == null) {
                        entries.add(ParsedEntry(i, rawId ?: "corrupted-$i", null, elemBytes?.size ?: 0, "第 ${i + 1} 条行程解析失败或字段无效"))
                    } else if (!seenTripIds.add(decoded.id)) {
                        entries.add(ParsedEntry(i, decoded.id, null, elemBytes.size, "备份包内存在重复行程 ID：${decoded.id}"))
                    } else {
                        entries.add(ParsedEntry(i, decoded.id, decoded, elemBytes.size, null))
                    }
                }

                return ParsedBackup(
                    detectedFormat = "backup_bundle",
                    bundleVersion = bundleVersion,
                    exportedAt = exportedAt,
                    sourcePlatform = sourcePlatform,
                    isVersionSupported = isSupported,
                    entries = entries,
                    deletedSessionIds = deletedIds,
                    sidecars = sidecars,
                    manualMarkers = markers,
                    vehicleProfiles = vehicleProfiles,
                    associatedDataWarnings = warnings
                )
            }

            val singleTrip = TripRecorderStore.decodeValidTrip(data)
            if (singleTrip != null) {
                return ParsedBackup(
                    detectedFormat = "single_trip",
                    bundleVersion = null,
                    exportedAt = singleTrip.summary.updatedAt ?: singleTrip.summary.endedAt,
                    sourcePlatform = null,
                    isVersionSupported = true,
                    entries = listOf(ParsedEntry(0, singleTrip.id, singleTrip, data.size, null)),
                    deletedSessionIds = emptyList(),
                    sidecars = emptyMap(),
                    manualMarkers = emptyList(),
                    vehicleProfiles = emptyMap(),
                    associatedDataWarnings = emptyList()
                )
            }

            if (!trimmedPrefix.startsWith("<")) {
                return ParsedBackup(
                    detectedFormat = "unknown",
                    bundleVersion = null,
                    exportedAt = null,
                    sourcePlatform = null,
                    isVersionSupported = false,
                    entries = listOf(ParsedEntry(0, null, null, data.size, "JSON 解析失败或不符合 NinebotDash 备份格式")),
                    deletedSessionIds = emptyList(),
                    sidecars = emptyMap(),
                    manualMarkers = emptyList(),
                    vehicleProfiles = emptyMap(),
                    associatedDataWarnings = emptyList()
                )
            }
        }

        // 2. GPX 1.1 path (via temporary read-only parse reusing TripArchiveTransfer)
        if (trimmedPrefix.startsWith("<") || ext == "gpx") {
            val tmpDir = File(System.getProperty("java.io.tmpdir"), "nbd_gpx_preview_${UUID.randomUUID()}")
            return try {
                val tmpStore = TripRecorderStore(tmpDir)
                val report = TripArchiveTransfer.importData(data, fileName, tmpStore, allowOverwrite = false)
                val parsedTrip = tmpStore.loadAll().firstOrNull()
                if (parsedTrip != null) {
                    ParsedBackup(
                        detectedFormat = "gpx",
                        bundleVersion = null,
                        exportedAt = parsedTrip.summary.endedAt,
                        sourcePlatform = "gpx",
                        isVersionSupported = true,
                        entries = listOf(ParsedEntry(0, parsedTrip.id, parsedTrip, data.size, null)),
                        deletedSessionIds = emptyList(),
                        sidecars = emptyMap(),
                        manualMarkers = emptyList(),
                        vehicleProfiles = emptyMap(),
                        associatedDataWarnings = emptyList()
                    )
                } else {
                    ParsedBackup(
                        detectedFormat = "gpx",
                        bundleVersion = null,
                        exportedAt = null,
                        sourcePlatform = "gpx",
                        isVersionSupported = true,
                        entries = listOf(ParsedEntry(0, null, null, data.size, report.errors.firstOrNull() ?: "GPX 解析失败")),
                        deletedSessionIds = emptyList(),
                        sidecars = emptyMap(),
                        manualMarkers = emptyList(),
                        vehicleProfiles = emptyMap(),
                        associatedDataWarnings = emptyList()
                    )
                }
            } finally {
                tmpDir.deleteRecursively()
            }
        }

        // 3. CSV path (UTF-8 / BOM / LF / CRLF / RFC4180 quoting / segment_index)
        if (ext == "csv" || looksLikeCsv(trimmedPrefix)) {
            val csvRes = parseCsvTrip(rawText, fileName)
            return csvRes.fold(
                onSuccess = { trip ->
                    ParsedBackup(
                        detectedFormat = "csv",
                        bundleVersion = null,
                        exportedAt = trip.summary.endedAt,
                        sourcePlatform = "csv",
                        isVersionSupported = true,
                        entries = listOf(ParsedEntry(0, trip.id, trip, data.size, null)),
                        deletedSessionIds = emptyList(),
                        sidecars = emptyMap(),
                        manualMarkers = emptyList(),
                        vehicleProfiles = emptyMap(),
                        associatedDataWarnings = emptyList()
                    )
                },
                onFailure = { err ->
                    ParsedBackup(
                        detectedFormat = "csv",
                        bundleVersion = null,
                        exportedAt = null,
                        sourcePlatform = "csv",
                        isVersionSupported = true,
                        entries = listOf(ParsedEntry(0, null, null, data.size, err.message ?: "CSV 解析失败")),
                        deletedSessionIds = emptyList(),
                        sidecars = emptyMap(),
                        manualMarkers = emptyList(),
                        vehicleProfiles = emptyMap(),
                        associatedDataWarnings = emptyList()
                    )
                }
            )
        }

        return ParsedBackup(
            detectedFormat = "unknown",
            bundleVersion = null,
            exportedAt = null,
            sourcePlatform = null,
            isVersionSupported = false,
            entries = listOf(ParsedEntry(0, null, null, data.size, "不支持的备份文件格式")),
            deletedSessionIds = emptyList(),
            sidecars = emptyMap(),
            manualMarkers = emptyList(),
            vehicleProfiles = emptyMap(),
            associatedDataWarnings = emptyList()
        )
    }

    private fun looksLikeCsv(prefix: String): Boolean {
        val lower = prefix.lowercase(Locale.US)
        return (lower.contains("lat") || lower.contains("latitude")) &&
            (lower.contains("lon") || lower.contains("lng") || lower.contains("longitude")) &&
            lower.contains(",")
    }

    private fun splitCsvRecords(text: String): List<List<String>> {
        val records = mutableListOf<List<String>>()
        var row = mutableListOf<String>()
        val field = StringBuilder()
        var inQuotes = false
        var i = 0
        while (i < text.length) {
            val ch = text[i]
            if (inQuotes) {
                if (ch == '"') {
                    if (i + 1 < text.length && text[i + 1] == '"') {
                        field.append('"')
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else {
                when (ch) {
                    '"' -> inQuotes = true
                    ',' -> {
                        row.add(field.toString())
                        field.clear()
                    }
                    '\r' -> {
                        row.add(field.toString())
                        field.clear()
                        if (row.any { it.isNotBlank() }) records.add(row)
                        row = mutableListOf()
                        if (i + 1 < text.length && text[i + 1] == '\n') i += 1
                    }
                    '\n' -> {
                        row.add(field.toString())
                        field.clear()
                        if (row.any { it.isNotBlank() }) records.add(row)
                        row = mutableListOf()
                    }
                    else -> field.append(ch)
                }
            }
            i += 1
        }
        row.add(field.toString())
        if (row.any { it.isNotBlank() }) records.add(row)
        return records
    }

    private fun parseCsvTrip(rawInput: String, fileName: String?): Result<RecordedTrip> {
        val clean = if (rawInput.startsWith("\uFEFF")) rawInput.substring(1) else rawInput
        val rows = splitCsvRecords(clean)
        if (rows.size < 2) {
            return Result.failure(IllegalArgumentException("CSV 缺少表头或有效数据行"))
        }
        val headers = rows[0].map { it.trim().lowercase(Locale.US) }
        fun col(vararg aliases: String): Int? = aliases.firstNotNullOfOrNull { a -> headers.indexOf(a).takeIf { it >= 0 } }

        val tsIdx = col("timestamp", "timestamp_unix", "timestamp_iso", "time", "ts")
            ?: return Result.failure(IllegalArgumentException("CSV 缺少时间戳列"))
        val latIdx = col("lat", "latitude", "lat_wgs84")
            ?: return Result.failure(IllegalArgumentException("CSV 缺少纬度列"))
        val lonIdx = col("lon", "lng", "longitude", "lon_wgs84")
            ?: return Result.failure(IllegalArgumentException("CSV 缺少经度列"))
        val segIdx = col("segment_index", "segment", "seg_index")
        val altIdx = col("altitude_m", "altitude", "alt", "ele")
        val speedIdx = col("speed_kmh", "speed")
        val powerIdx = col("power_w", "power_watts", "power")
        val voltIdx = col("voltage_v", "voltage")
        val currIdx = col("current_a", "current")
        val socIdx = col("soc_pct", "soc_percent", "soc")
        val deltaIdx = col("cell_delta_mv", "delta_mv")
        val gearIdx = col("gear_raw", "gear")

        fun parseTime(raw: String): Double? {
            val s = raw.trim()
            s.toDoubleOrNull()?.takeIf { it.isFinite() }?.let { return it }
            return runCatching {
                val inst = Instant.parse(s)
                inst.epochSecond + inst.nano / 1_000_000_000.0
            }.getOrNull()
        }

        val pts = mutableListOf<TripTrackPoint>()
        val segIds = mutableListOf<Int>()
        var invalidRows = 0
        for (row in rows.drop(1)) {
            if (row.size <= maxOf(tsIdx, maxOf(latIdx, lonIdx))) {
                invalidRows += 1
                continue
            }
            val ts = parseTime(row[tsIdx])
            val lat = row[latIdx].trim().toDoubleOrNull()
            val lon = row[lonIdx].trim().toDoubleOrNull()
            if (ts == null || lat == null || lon == null || !TripGeoMath.isValidCoordinate(lat, lon)) {
                invalidRows += 1
                continue
            }
            val seg = segIdx?.takeIf { it < row.size }?.let { row[it].trim().toIntOrNull() } ?: 0
            fun optD(idx: Int?) = idx?.takeIf { it < row.size }?.let { row[it].trim().toDoubleOrNull()?.takeIf { v -> v.isFinite() } }
            fun optI(idx: Int?) = idx?.takeIf { it < row.size }?.let { row[it].trim().toIntOrNull() }

            pts.add(
                TripTrackPoint(
                    timestamp = ts,
                    latitude = lat,
                    longitude = lon,
                    altitudeMeters = optD(altIdx) ?: 0.0,
                    speedKmh = optD(speedIdx)?.takeIf { it >= 0.0 } ?: -1.0,
                    powerWatts = optD(powerIdx),
                    cellDeltaMv = optI(deltaIdx),
                    voltageV = optD(voltIdx),
                    currentA = optD(currIdx),
                    socPercent = optI(socIdx),
                    gearRaw = optI(gearIdx)
                )
            )
            segIds.add(seg)
        }
        if (pts.isEmpty()) return Result.failure(IllegalArgumentException("CSV 无有效轨迹点"))
        if (invalidRows > 0) return Result.failure(IllegalArgumentException("CSV 包含 $invalidRows 行无效记录"))

        var distMeters = 0.0
        var activeDurationSec = 0.0
        var maxSpeed = 0.0
        var peakPower = 0.0
        var peakRegen = 0.0
        for (i in pts.indices) {
            val pt = pts[i]
            if (pt.speedKmh > maxSpeed) maxSpeed = pt.speedKmh
            pt.powerWatts?.let { p ->
                if (p > peakPower) peakPower = p
                if (p < 0 && -p > peakRegen) peakRegen = -p
            }
            if (i > 0 && segIds[i] == segIds[i - 1]) {
                val prev = pts[i - 1]
                val d = TripGeoMath.haversineMeters(prev.latitude, prev.longitude, pt.latitude, pt.longitude)
                if (d.isFinite() && d < 5000.0) distMeters += d
                val dt = pt.timestamp - prev.timestamp
                if (dt.isFinite() && dt > 0.0) activeDurationSec += dt
            }
        }
        val startedAt = pts.first().timestamp
        val endedAt = max(startedAt, pts.last().timestamp)
        val durationSec = max(1.0, activeDurationSec)
        val distKm = distMeters / 1000.0
        val avgSpeed = (distKm / durationSec) * 3600.0
        val segmentDescriptors = TripSegmentDescriptor.buildFromSegmentIds(pts, segIds)
        val segmentRunCount = segmentDescriptors?.size ?: 1
        val fpPoints = pts.map { pt ->
            GpxDeterministicFingerprint.Point(
                latitude = pt.latitude,
                longitude = pt.longitude,
                altitudeMeters = pt.altitudeMeters,
                timestamp = pt.timestamp
            )
        }
        val tripId = "csv-${GpxDeterministicFingerprint.fnv1a64Hex("${GpxDeterministicFingerprint.sessionId(fpPoints)}|$segmentRunCount")}"
        val summary = CustomTripArchiveSummary(
            id = tripId,
            startedAt = startedAt,
            endedAt = endedAt,
            distanceKm = distKm,
            durationSec = durationSec,
            maxSpeedKmh = maxSpeed,
            avgSpeedKmh = avgSpeed,
            peakPowerWatts = peakPower,
            peakRegenWatts = peakRegen,
            consumedWh = 0.0,
            regenWh = 0.0,
            avgWhPerKm = null,
            maxCellDeltaMv = pts.mapNotNull { it.cellDeltaMv }.maxOrNull(),
            maxCellTempC = null,
            maxMosTempC = null,
            archiveReason = "csv_import",
            note = fileName?.let { "CSV 导入：$it" } ?: "CSV 导入",
            updatedAt = endedAt
        )
        return Result.success(
            RecordedTrip(
                schemaVersion = RecordedTrip.CURRENT_SCHEMA_VERSION,
                summary = summary,
                trackPoints = pts,
                segments = segmentDescriptors
            )
        )
    }

    // MARK: - JSON Encoders / Decoders

    internal fun encodeExtendedBundle(bundle: ExtendedTripBackupBundle): String {
        val sb = StringBuilder(bundle.trips.size * 512 + 512)
        sb.append("{\n")
        sb.append("  \"bundleVersion\": ").append(bundle.bundleVersion).append(",\n")
        sb.append("  \"deletedSessionIds\": [")
        bundle.deletedSessionIds.forEachIndexed { idx, s ->
            if (idx > 0) sb.append(", ")
            sb.append(jsonStr(s))
        }
        sb.append("],\n")
        sb.append("  \"exportedAt\": ").append(bundle.exportedAt).append(",\n")
        sb.append("  \"sourcePlatform\": ").append(jsonStr(bundle.sourcePlatform)).append(",\n")
        if (!bundle.sidecars.isNullOrEmpty()) {
            sb.append("  \"sidecars\": {")
            bundle.sidecars.entries.forEachIndexed { idx, (tid, meta) ->
                if (idx > 0) sb.append(',')
                sb.append(jsonStr(tid)).append(':').append(encodeSidecar(meta))
            }
            sb.append("},\n")
        }
        if (!bundle.manualMarkers.isNullOrEmpty()) {
            sb.append("  \"manualMarkers\": [")
            bundle.manualMarkers.forEachIndexed { idx, m ->
                if (idx > 0) sb.append(',')
                sb.append(encodeMarker(m, forExternalBackupExport = true))
            }
            sb.append("],\n")
        }
        if (!bundle.vehicleProfiles.isNullOrEmpty()) {
            sb.append("  \"vehicleProfiles\": {")
            bundle.vehicleProfiles.entries.forEachIndexed { idx, (vid, label) ->
                if (idx > 0) sb.append(',')
                sb.append(jsonStr(vid)).append(':').append(jsonStr(label))
            }
            sb.append("},\n")
        }
        sb.append("  \"trips\": [")
        bundle.trips.forEachIndexed { idx, trip ->
            if (idx > 0) sb.append(',')
            sb.append(TripJsonCodec.encodeRecordedTrip(trip))
        }
        sb.append("]\n")
        sb.append("}\n")
        return sb.toString()
    }

    private fun encodeSidecar(meta: RideTripSidecarMetadata): String =
        MiniJson.stringify(RideTripSidecarStore.encodeMetadataToMap(meta))

    private fun mapToSidecar(map: Map<String, Any?>): RideTripSidecarMetadata =
        RideTripSidecarStore.decodeMetadataFromMap(map)

    private fun decodeSidecar(raw: String): RideTripSidecarMetadata? =
        runCatching { MiniJson.parseObject(raw) }.getOrNull()?.let { mapToSidecar(it) }

    private fun encodeMarker(m: TripManualMarker, forExternalBackupExport: Boolean = false): String {
        val map = LinkedHashMap<String, Any?>()
        map["id"] = m.id
        map["tripId"] = m.tripId
        map["rideSessionId"] = m.rideSessionId
        map["timestamp"] = m.timestamp
        map["kind"] = m.kind.rawValue
        map["elapsedSec"] = m.elapsedSec
        map["latitude"] = m.latitude
        map["longitude"] = m.longitude
        map["altitudeMeters"] = m.altitudeMeters
        map["speedKmh"] = m.speedKmh
        map["powerWatts"] = m.powerWatts
        map["currentA"] = m.currentA
        map["voltageV"] = m.voltageV
        map["socPercent"] = m.socPercent
        map["note"] = m.note
        map["isHistoricalManual"] = m.isHistoricalManual
        map["isUnassignedFromRevert"] = m.isUnassignedFromRevert
        // Cross-platform wire contract: Swift TripManualMarker reads `createdAt` as the marker's selected
        // trip-timeline moment (no separate `timestamp` field). For external backup export, emit `m.timestamp`
        // as `createdAt` so both new and legacy Android historical markers keep their exact ride moment on iOS;
        // internal rollback snapshots (forExternalBackupExport=false) preserve local `m.createdAt` verbatim.
        map["createdAt"] = if (forExternalBackupExport) m.timestamp else m.createdAt
        map["updatedAt"] = m.updatedAt
        return MiniJson.stringify(map)
    }

    private fun mapToMarker(map: Map<String, Any?>): TripManualMarker? {
        val id = (map["id"] as? String)?.takeIf { it.isNotBlank() } ?: return null
        val createdAt = (map["createdAt"] as? Number)?.toDouble()
        val ts = (map["timestamp"] as? Number)?.toDouble() ?: createdAt ?: return null
        if (!ts.isFinite()) return null
        return TripManualMarker(
            id = id,
            tripId = map["tripId"] as? String,
            rideSessionId = map["rideSessionId"] as? String,
            timestamp = ts,
            kind = TripManualMarkerKind.fromRaw(map["kind"] as? String),
            elapsedSec = (map["elapsedSec"] as? Number)?.toDouble(),
            latitude = (map["latitude"] as? Number)?.toDouble(),
            longitude = (map["longitude"] as? Number)?.toDouble(),
            altitudeMeters = (map["altitudeMeters"] as? Number)?.toDouble(),
            speedKmh = (map["speedKmh"] as? Number)?.toDouble(),
            powerWatts = (map["powerWatts"] as? Number)?.toDouble(),
            currentA = (map["currentA"] as? Number)?.toDouble(),
            voltageV = (map["voltageV"] as? Number)?.toDouble(),
            socPercent = (map["socPercent"] as? Number)?.toInt(),
            note = map["note"] as? String,
            isHistoricalManual = (map["isHistoricalManual"] as? Boolean) ?: false,
            isUnassignedFromRevert = (map["isUnassignedFromRevert"] as? Boolean) ?: false,
            createdAt = createdAt ?: ts,
            updatedAt = (map["updatedAt"] as? Number)?.toDouble() ?: (createdAt ?: ts)
        )
    }

    private fun decodeMarker(raw: String): TripManualMarker? =
        runCatching { MiniJson.parseObject(raw) }.getOrNull()?.let { mapToMarker(it) }

    private fun encodeManifest(m: RestoreTransactionManifest): String {
        fun snapMapToJson(src: Map<String, RestoreEntitySnapshot>): Map<String, Any?> {
            val out = LinkedHashMap<String, Any?>()
            for ((k, s) in src) {
                out[k] = mapOf(
                    "entityId" to s.entityId,
                    "existedBefore" to s.existedBefore,
                    "snapshotFileName" to s.snapshotFileName,
                    "preWriteDigest" to s.preWriteDigest,
                    "postWriteDigest" to s.postWriteDigest
                )
            }
            return out
        }
        val root = linkedMapOf<String, Any?>(
            "schemaVersion" to m.schemaVersion,
            "txId" to m.txId,
            "phase" to m.phase.rawValue,
            "createdAt" to m.createdAt,
            "updatedAt" to m.updatedAt,
            "lastError" to m.lastError,
            "allocatedTargetIdBySourceId" to m.allocatedTargetIdBySourceId,
            "plannedTripIds" to m.plannedTripIds,
            "tripSnapshots" to snapMapToJson(m.tripSnapshots),
            "sidecarSnapshots" to snapMapToJson(m.sidecarSnapshots),
            "markerSnapshots" to snapMapToJson(m.markerSnapshots),
            "vehicleSnapshots" to snapMapToJson(m.vehicleSnapshots)
        )
        return MiniJson.stringify(root)
    }

    @Suppress("UNCHECKED_CAST")
    private fun decodeManifest(raw: String): RestoreTransactionManifest? {
        val root = runCatching { MiniJson.parseObject(raw) }.getOrNull() ?: return null
        val txId = (root["txId"] as? String)?.takeIf { it.isNotBlank() } ?: return null
        val phase = RestoreTransactionPhase.fromRaw(root["phase"] as? String) ?: return null
        fun parseSnapMap(key: String): LinkedHashMap<String, RestoreEntitySnapshot> {
            val out = LinkedHashMap<String, RestoreEntitySnapshot>()
            val obj = root[key] as? Map<String, Any?> ?: return out
            for ((k, v) in obj) {
                val sMap = v as? Map<String, Any?> ?: continue
                val eid = (sMap["entityId"] as? String) ?: k
                val existed = (sMap["existedBefore"] as? Boolean) ?: false
                out[k] = RestoreEntitySnapshot(
                    entityId = eid,
                    existedBefore = existed,
                    snapshotFileName = sMap["snapshotFileName"] as? String,
                    preWriteDigest = sMap["preWriteDigest"] as? String,
                    postWriteDigest = sMap["postWriteDigest"] as? String
                )
            }
            return out
        }
        val alloc = LinkedHashMap<String, String>()
        (root["allocatedTargetIdBySourceId"] as? Map<*, *>)?.forEach { (k, v) ->
            if (k is String && v is String) alloc[k] = v
        }
        val planned = (root["plannedTripIds"] as? List<*>)?.mapNotNull { it as? String }?.toMutableList() ?: mutableListOf()
        return RestoreTransactionManifest(
            schemaVersion = (root["schemaVersion"] as? Number)?.toInt() ?: 1,
            txId = txId,
            phase = phase,
            createdAt = (root["createdAt"] as? Number)?.toDouble() ?: 0.0,
            updatedAt = (root["updatedAt"] as? Number)?.toDouble() ?: 0.0,
            lastError = root["lastError"] as? String,
            allocatedTargetIdBySourceId = alloc,
            plannedTripIds = planned,
            tripSnapshots = parseSnapMap("tripSnapshots"),
            sidecarSnapshots = parseSnapMap("sidecarSnapshots"),
            markerSnapshots = parseSnapMap("markerSnapshots"),
            vehicleSnapshots = parseSnapMap("vehicleSnapshots")
        )
    }

    // MARK: - Helpers

    private fun jsonStr(raw: String): String = MiniJson.stringify(raw)

    private fun sanitizeFileComponent(raw: String): String {
        val prefix = raw.replace(Regex("[^A-Za-z0-9_-]"), "_").take(32)
        val hash = sha256Hex(raw).take(16)
        return "${prefix}_$hash"
    }

    private fun readEffectiveDeletionExists(
        sessionId: String,
        storageDir: File,
        fs: TripFileSystem,
        outboxStore: TripSyncOutboxStore?,
        activeSyncScopeId: String?
    ): Boolean? {
        val localDeleted = when (val outcome = TripFolderSyncEngine.readLocalTombstonesOutcome(storageDir, fs)) {
            is TripTombstoneReadOutcome.Loaded -> sessionId in outcome.sessionIds
            is TripTombstoneReadOutcome.IOFailure -> return null
        }
        if (localDeleted) return true
        if (!activeSyncScopeId.isNullOrBlank()) {
            val effOutbox = outboxStore ?: TripSyncOutboxStore(storageDir, fs)
            val pendingDeleted = when (val p = effOutbox.readPendingDeletionEntriesOutcome(activeSyncScopeId)) {
                is TripOutboxReadOutcome.Loaded -> sessionId in p.value.keys
                is TripOutboxReadOutcome.IOFailure -> return null
            }
            if (pendingDeleted) return true
            val confirmedDeleted = when (val c = effOutbox.readConfirmedDeletionsOutcome(activeSyncScopeId)) {
                is TripTombstoneReadOutcome.Loaded -> sessionId in c.sessionIds
                is TripTombstoneReadOutcome.IOFailure -> return null
            }
            if (confirmedDeleted) return true
        }
        return false
    }

    private fun computeLocalRevision(digests: Map<String, String>, deletedIds: Set<String>): String {
        val tPart = digests.keys.sorted().joinToString("|") { "$it:${digests[it]}" }
        val dPart = deletedIds.sorted().joinToString(",")
        return sha256Hex("$tPart##$dPart")
    }

    private fun findSuspectedDuplicate(backupTrip: RecordedTrip, localTrips: List<RecordedTrip>): RecordedTrip? {
        val start = backupTrip.summary.startedAt
        val distM = max(0.0, backupTrip.summary.distanceKm * 1000.0)
        var best: Pair<RecordedTrip, Double>? = null
        for (local in localTrips) {
            if (local.id == backupTrip.id) continue
            val startDiff = abs(start - local.summary.startedAt)
            if (startDiff > 120.0) continue
            val localDistM = max(0.0, local.summary.distanceKm * 1000.0)
            val distDiff = abs(distM - localDistM)
            if (distDiff > max(50.0, localDistM * 0.03)) continue
            val score = startDiff + distDiff * 0.1
            if (best == null || score < best.second) best = Pair(local, score)
        }
        return best?.first
    }

    private fun resolveDecision(item: BackupPreviewItem, plan: BackupRestorePlan): BackupConflictDecision {
        plan.decisionsByTripId[item.id]?.let { return it }
        return if (item.category == BackupPreviewCategory.NEW) {
            BackupConflictDecision.IMPORT_AS_NEW_ONLY
        } else {
            BackupConflictDecision.SKIP
        }
    }

    private fun cloneTripWithNewId(trip: RecordedTrip, newId: String): RecordedTrip =
        trip.copy(summary = trip.summary.copy(id = newId))

    private fun mergeSidecar(existing: RideTripSidecarMetadata, incoming: RideTripSidecarMetadata): RideTripSidecarMetadata {
        val mergedTags = (existing.tags + incoming.tags).distinct()
        return existing.copy(
            tags = mergedTags,
            vehicleSnapshotName = existing.vehicleSnapshotName ?: incoming.vehicleSnapshotName,
            batteryDeviceUUID = existing.batteryDeviceUUID ?: incoming.batteryDeviceUUID,
            batterySnapshotLabel = existing.batterySnapshotLabel ?: incoming.batterySnapshotLabel,
            batteryCapacityAh = existing.batteryCapacityAh ?: incoming.batteryCapacityAh,
            batteryNominalVoltageV = existing.batteryNominalVoltageV ?: incoming.batteryNominalVoltageV,
            batteryNominalWh = existing.batteryNominalWh ?: incoming.batteryNominalWh,
            modTag = existing.modTag ?: incoming.modTag,
            odometerSnapshot = existing.odometerSnapshot ?: incoming.odometerSnapshot
        )
    }

    private fun emptyCorruptedReport(format: String, reason: String): BackupRestorePreviewReport =
        BackupRestorePreviewReport(
            detectedFormat = format,
            bundleVersion = null,
            exportedAt = null,
            sourcePlatform = null,
            isVersionSupported = false,
            totalTripCount = 0,
            dateRangeStart = null,
            dateRangeEnd = null,
            totalDistanceMeters = 0.0,
            newItems = emptyList(),
            exactDuplicateItems = emptyList(),
            idConflictItems = emptyList(),
            suspectedDuplicateItems = emptyList(),
            deletedLocallyItems = emptyList(),
            corruptedOrUnsupportedItems = listOf(
                BackupPreviewItem("invalid", 0, BackupPreviewCategory.CORRUPTED_OR_UNSUPPORTED, reason = reason)
            ),
            estimatedAdditionalStorageBytes = 0,
            deletedSessionIdsInBackup = emptyList(),
            sidecarsInBackup = emptyMap(),
            manualMarkersInBackup = emptyList(),
            vehicleProfilesInBackup = emptyMap(),
            associatedDataWarnings = emptyList(),
            localStoreRevision = "",
            localSnapshotsByTripId = emptyMap()
        )
}
