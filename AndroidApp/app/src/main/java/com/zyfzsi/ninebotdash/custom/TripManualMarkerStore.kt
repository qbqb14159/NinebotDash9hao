// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.custom.TripManualMarker
import com.zyfzsi.ninebotdash.core.custom.TripManualMarkerBundle
import com.zyfzsi.ninebotdash.core.custom.TripManualMarkerKind
import com.zyfzsi.ninebotdash.core.hottheme.MiniJson
import java.io.File
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.abs

/**
 * F04: Persistent store for ride manual markers (`manual_markers.json`).
 *
 * Parity & safety guarantees (1:1 with iOS `TripManualMarkerStore.swift` + Android discard compensation):
 * - Single dedicated FIFO serial persistence executor to eliminate async-archive / live-marker races.
 * - Strict fail-closed `StorageState`:
 *   - Missing file (`ENOENT`) → `Healthy` (empty store).
 *   - Transient I/O / permission error → `ReadFailed` (blocks writes so existing file is never clobbered).
 *   - 0-byte file, malformed JSON, invalid schema, or duplicate marker IDs → `Corrupted` (blocks ALL writes).
 * - Strict write-before-commit: in-memory map mutates ONLY AFTER `fileSystem.writeAtomic` succeeds.
 * - Live markers stay bound to `rideSessionId` until formal archive succeeds (`bindRideSession`), never pre-bound.
 * - Discarding a draft detaches live markers to manageable unassigned markers (`isUnassignedFromRevert = true`).
 *   If writing `manual_markers.json` fails during discard, the discarded `sessionId` is recorded in a durable
 *   compensation queue (`manual_markers_pending_discards.json`) and replayed on startup recovery or subsequent writes.
 */
class TripManualMarkerStore(
    val storageDir: File,
    private val fileSystem: TripFileSystem = DefaultTripFileSystem(),
    private val debounceIntervalSec: Double = DEFAULT_DEBOUNCE_INTERVAL_SEC,
    private val nowProvider: () -> Double = { System.currentTimeMillis() / 1000.0 },
    private val ownsExecutor: Boolean = true,
    private val persistenceExecutor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "NinebotDash-ManualMarkerStore").apply { isDaemon = true }
    }
) {
    sealed class StorageState {
        data object Healthy : StorageState()
        data class ReadFailed(val message: String) : StorageState()
        data class Corrupted(val reason: String) : StorageState()
    }

    sealed class MarkerStoreError(val userMessage: String) : Exception(userMessage) {
        data class StorageBlocked(val state: StorageState) : MarkerStoreError(
            when (state) {
                is StorageState.Corrupted -> "打点存储文件已损坏（${state.reason}），已禁止写入以保护原始数据"
                is StorageState.ReadFailed -> "打点存储文件读取失败（${state.message}），已暂停写入以保护原始数据"
                StorageState.Healthy -> "打点存储不可用"
            }
        )

        data class PersistenceFailed(val persistenceError: TripPersistenceError) : MarkerStoreError(
            persistenceError.userFacingMessage
        )

        data class InvalidBundle(val reason: String) : MarkerStoreError("打点数据包无效：$reason")
        data class MarkerNotFound(val markerId: String) : MarkerStoreError("未找到指定打点（$markerId）")
        data object Debounced : MarkerStoreError("操作过于频繁，请稍后再打点")
        data class InvalidArgument(val reason: String) : MarkerStoreError(reason)
    }

    data class RecoveryReport(
        val boundCount: Int,
        val detachedCount: Int
    )

    val storageFile: File get() = File(storageDir, STORAGE_FILE_NAME)
    val pendingDiscardsFile: File get() = File(storageDir, PENDING_DISCARDS_FILE_NAME)

    private val lock = Any()
    private val markersById = LinkedHashMap<String, TripManualMarker>()
    private val pendingDiscardSessionIds = LinkedHashSet<String>()
    private var _storageState: StorageState = StorageState.Healthy
    private var _revision: Long = 0L
    private var lastLiveAddTimestamp: Double = Double.NEGATIVE_INFINITY

    @Volatile
    var onRevisionChanged: ((Long) -> Unit)? = null

    val storageState: StorageState
        get() = synchronized(lock) { _storageState }

    val revision: Long
        get() = synchronized(lock) { _revision }

    init {
        reloadFromDiskLocked()
    }

    fun shutdown() {
        if (ownsExecutor) {
            persistenceExecutor.shutdown()
        }
    }

    /** Blocks until all previously queued async operations on [persistenceExecutor] complete. */
    fun awaitIdle() {
        runCatching {
            persistenceExecutor.submit(Callable { Unit }).get()
        }
    }

    /** Re-reads `manual_markers.json` and `manual_markers_pending_discards.json` from disk. */
    fun reloadFromDisk(): StorageState = synchronized(lock) {
        reloadFromDiskLocked()
        _storageState
    }

    // MARK: - Read Queries

    fun allMarkers(): List<TripManualMarker> = synchronized(lock) {
        markersById.values.sortedWith(compareBy<TripManualMarker> { it.timestamp }.thenBy { it.createdAt })
    }

    fun markerById(markerId: String): TripManualMarker? = synchronized(lock) {
        markersById[markerId]
    }

    fun markersForTripId(tripId: String): List<TripManualMarker> = synchronized(lock) {
        if (tripId.isBlank()) return@synchronized emptyList()
        markersById.values
            .filter { it.tripId == tripId }
            .sortedWith(compareBy<TripManualMarker> { it.timestamp }.thenBy { it.createdAt })
    }

    fun markersForRideSessionId(rideSessionId: String): List<TripManualMarker> = synchronized(lock) {
        if (rideSessionId.isBlank()) return@synchronized emptyList()
        markersById.values
            .filter { it.rideSessionId == rideSessionId && it.tripId == null }
            .sortedWith(compareBy<TripManualMarker> { it.timestamp }.thenBy { it.createdAt })
    }

    fun unassignedMarkers(): List<TripManualMarker> = synchronized(lock) {
        markersById.values
            .filter { it.isUnassigned }
            .sortedWith(compareByDescending<TripManualMarker> { it.timestamp }.thenByDescending { it.createdAt })
    }

    fun unboundLiveMarkers(): List<TripManualMarker> = synchronized(lock) {
        markersById.values
            .filter { it.tripId == null && !it.rideSessionId.isNullOrBlank() }
            .sortedBy { it.timestamp }
    }

    fun pendingDiscardCompensations(): Set<String> = synchronized(lock) {
        LinkedHashSet(pendingDiscardSessionIds)
    }

    // MARK: - Synchronous CRUD (Write-Before-Commit)

    fun addLiveMarker(
        rideSessionId: String,
        kind: TripManualMarkerKind,
        timestamp: Double? = null,
        note: String? = null,
        latitude: Double? = null,
        longitude: Double? = null,
        speedKmh: Double? = null,
        powerWatts: Double? = null,
        socPercent: Int? = null,
        voltageV: Double? = null,
        currentA: Double? = null,
        altitudeMeters: Double? = null,
        elapsedSec: Double? = null,
        id: String = UUID.randomUUID().toString()
    ): Result<TripManualMarker> {
        val cleanSession = rideSessionId.trim()
        if (cleanSession.isEmpty()) {
            return Result.failure(MarkerStoreError.InvalidArgument("缺少有效的骑行会话 ID"))
        }
        val revNotify: Long?
        val outcome: Result<TripManualMarker> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val now = nowProvider()
            if (debounceIntervalSec > 0.0 &&
                lastLiveAddTimestamp.isFinite() &&
                (now - lastLiveAddTimestamp) >= 0.0 &&
                (now - lastLiveAddTimestamp) < debounceIntervalSec
            ) {
                return@synchronized Result.failure(MarkerStoreError.Debounced)
            }
            val cleanId = id.trim().ifEmpty { UUID.randomUUID().toString() }
            if (markersById.containsKey(cleanId)) {
                return@synchronized Result.failure(MarkerStoreError.InvalidArgument("打点 ID 已存在：$cleanId"))
            }
            val ts = timestamp?.takeIf { it.isFinite() } ?: now
            val marker = TripManualMarker(
                id = cleanId,
                tripId = null,
                rideSessionId = cleanSession,
                timestamp = ts,
                kind = kind,
                note = note?.trim()?.takeIf { it.isNotEmpty() },
                latitude = latitude?.takeIf { it.isFinite() },
                longitude = longitude?.takeIf { it.isFinite() },
                speedKmh = speedKmh?.takeIf { it.isFinite() },
                powerWatts = powerWatts?.takeIf { it.isFinite() },
                socPercent = socPercent,
                voltageV = voltageV?.takeIf { it.isFinite() },
                currentA = currentA?.takeIf { it.isFinite() },
                altitudeMeters = altitudeMeters?.takeIf { it.isFinite() },
                isHistoricalManual = false,
                createdAt = ts,
                updatedAt = now,
                isUnassignedFromRevert = false
            )
            val candidate = LinkedHashMap(markersById)
            candidate[marker.id] = marker
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById[marker.id] = marker
            lastLiveAddTimestamp = now
            _revision += 1L
            Result.success(marker)
        }
        revNotify = if (outcome.isSuccess) synchronized(lock) { _revision } else null
        if (revNotify != null) onRevisionChanged?.invoke(revNotify)
        return outcome
    }

    fun addHistoricalMarker(
        tripId: String,
        kind: TripManualMarkerKind,
        timestamp: Double,
        note: String? = null,
        latitude: Double? = null,
        longitude: Double? = null,
        speedKmh: Double? = null,
        powerWatts: Double? = null,
        socPercent: Int? = null,
        voltageV: Double? = null,
        currentA: Double? = null,
        altitudeMeters: Double? = null,
        elapsedSec: Double? = null,
        id: String = UUID.randomUUID().toString()
    ): Result<TripManualMarker> {
        val cleanTrip = tripId.trim()
        if (cleanTrip.isEmpty()) {
            return Result.failure(MarkerStoreError.InvalidArgument("缺少有效的行程 ID"))
        }
        if (!timestamp.isFinite()) {
            return Result.failure(MarkerStoreError.InvalidArgument("打点时间戳无效"))
        }
        val outcome: Result<TripManualMarker> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val now = nowProvider()
            val cleanId = id.trim().ifEmpty { UUID.randomUUID().toString() }
            if (markersById.containsKey(cleanId)) {
                return@synchronized Result.failure(MarkerStoreError.InvalidArgument("打点 ID 已存在：$cleanId"))
            }
            val marker = TripManualMarker(
                id = cleanId,
                tripId = cleanTrip,
                rideSessionId = null,
                timestamp = timestamp,
                kind = kind,
                note = note?.trim()?.takeIf { it.isNotEmpty() },
                latitude = latitude?.takeIf { it.isFinite() },
                longitude = longitude?.takeIf { it.isFinite() },
                speedKmh = speedKmh?.takeIf { it.isFinite() },
                powerWatts = powerWatts?.takeIf { it.isFinite() },
                socPercent = socPercent,
                voltageV = voltageV?.takeIf { it.isFinite() },
                currentA = currentA?.takeIf { it.isFinite() },
                altitudeMeters = altitudeMeters?.takeIf { it.isFinite() },
                elapsedSec = elapsedSec?.takeIf { it.isFinite() && it >= 0.0 },
                isHistoricalManual = true,
                createdAt = timestamp,
                updatedAt = now,
                isUnassignedFromRevert = false
            )
            val candidate = LinkedHashMap(markersById)
            candidate[marker.id] = marker
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById[marker.id] = marker
            _revision += 1L
            Result.success(marker)
        }
        if (outcome.isSuccess) onRevisionChanged?.invoke(revision)
        return outcome
    }

    fun updateMarker(
        markerId: String,
        kind: TripManualMarkerKind? = null,
        note: String? = null,
        clearNote: Boolean = false
    ): Result<TripManualMarker> {
        val outcome: Result<TripManualMarker> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val existing = markersById[markerId]
                ?: return@synchronized Result.failure(MarkerStoreError.MarkerNotFound(markerId))
            val nextNote = when {
                clearNote -> null
                note != null -> note.trim().takeIf { it.isNotEmpty() }
                else -> existing.note
            }
            val updated = existing.copy(
                kind = kind ?: existing.kind,
                note = nextNote,
                updatedAt = nowProvider()
            )
            val candidate = LinkedHashMap(markersById)
            candidate[markerId] = updated
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById[markerId] = updated
            _revision += 1L
            Result.success(updated)
        }
        if (outcome.isSuccess) onRevisionChanged?.invoke(revision)
        return outcome
    }

    fun deleteMarker(markerId: String): Result<Boolean> {
        val outcome: Result<Boolean> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            if (!markersById.containsKey(markerId)) {
                return@synchronized Result.success(false)
            }
            val candidate = LinkedHashMap(markersById)
            candidate.remove(markerId)
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById.remove(markerId)
            _revision += 1L
            Result.success(true)
        }
        if (outcome.getOrNull() == true) onRevisionChanged?.invoke(revision)
        return outcome
    }

    fun reassignMarker(markerId: String, toTripId: String): Result<TripManualMarker> {
        val cleanTrip = toTripId.trim()
        if (cleanTrip.isEmpty()) {
            return Result.failure(MarkerStoreError.InvalidArgument("目标行程 ID 不能为空"))
        }
        val outcome: Result<TripManualMarker> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val existing = markersById[markerId]
                ?: return@synchronized Result.failure(MarkerStoreError.MarkerNotFound(markerId))
            val updated = existing.copy(
                tripId = cleanTrip,
                rideSessionId = null,
                isUnassignedFromRevert = false,
                updatedAt = nowProvider()
            )
            val candidate = LinkedHashMap(markersById)
            candidate[markerId] = updated
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById[markerId] = updated
            _revision += 1L
            Result.success(updated)
        }
        if (outcome.isSuccess) onRevisionChanged?.invoke(revision)
        return outcome
    }

    /**
     * F07: Lock-protected atomic CAS update/delete for a single manual marker (single atomic persist,
     * never delete-then-import).
     * - [digestFn] computes the full persistence digest of an existing marker.
     * - When [expectedDigest] is `null`, succeeds only if [markerId] does not exist.
     * - When [expectedDigest] is non-null, succeeds only if [markerId] exists and its digest matches.
     */
    fun compareAndSetMarker(
        markerId: String,
        expectedDigest: String?,
        newMarker: TripManualMarker?,
        digestFn: (TripManualMarker) -> String
    ): Result<Boolean> {
        val outcome: Result<Boolean> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val current = markersById[markerId]
            val currentDigest = current?.let(digestFn)
            if (currentDigest != expectedDigest) {
                return@synchronized Result.success(false)
            }
            val candidate = LinkedHashMap(markersById)
            if (newMarker == null) {
                candidate.remove(markerId)
            } else {
                candidate[markerId] = newMarker
            }
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById.clear()
            markersById.putAll(candidate)
            _revision += 1L
            Result.success(true)
        }
        if (outcome.getOrNull() == true) onRevisionChanged?.invoke(revision)
        return outcome
    }

    // MARK: - Lifecycle Binding, Recovery & Discard-Draft Compensation

    /**
     * Binds all unbound live markers from [rideSessionId] to the formally archived [toTripId].
     * MUST only be called AFTER formal trip archive succeeds.
     */
    fun bindRideSession(rideSessionId: String, toTripId: String): Result<Int> {
        val cleanSession = rideSessionId.trim()
        val cleanTrip = toTripId.trim()
        if (cleanSession.isEmpty() || cleanTrip.isEmpty()) return Result.success(0)
        val outcome: Result<Int> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val now = nowProvider()
            val candidate = LinkedHashMap(markersById)
            var count = 0
            for ((id, m) in markersById) {
                if (m.tripId == null && m.rideSessionId == cleanSession) {
                    candidate[id] = m.copy(
                        tripId = cleanTrip,
                        rideSessionId = null,
                        isUnassignedFromRevert = false,
                        updatedAt = now
                    )
                    count += 1
                }
            }
            if (count == 0) {
                if (pendingDiscardSessionIds.remove(cleanSession)) {
                    persistPendingDiscardsBestEffortLocked()
                }
                return@synchronized Result.success(0)
            }
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById.clear()
            markersById.putAll(candidate)
            if (pendingDiscardSessionIds.remove(cleanSession)) {
                persistPendingDiscardsBestEffortLocked()
            }
            _revision += 1L
            Result.success(count)
        }
        if ((outcome.getOrNull() ?: 0) > 0) onRevisionChanged?.invoke(revision)
        return outcome
    }

    /**
     * Detaches live markers belonging to a discarded draft [rideSessionId] into manageable unassigned markers.
     *
     * If persisting `manual_markers.json` fails (e.g., ENOSPC / EIO / StorageBlocked), [rideSessionId] is
     * persisted into the durable compensation queue (`manual_markers_pending_discards.json`) so startup
     * recovery or subsequent calls automatically retry and complete the detach.
     */
    fun detachMarkersForDiscardedSession(
        rideSessionId: String,
        recordPendingCompensation: Boolean = true
    ): Result<Int> {
        val cleanSession = rideSessionId.trim()
        if (cleanSession.isEmpty()) return Result.success(0)
        val outcome: Result<Int> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                if (recordPendingCompensation) {
                    pendingDiscardSessionIds.add(cleanSession)
                    persistPendingDiscardsBestEffortLocked()
                }
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val now = nowProvider()
            val candidate = LinkedHashMap(markersById)
            var count = 0
            for ((id, m) in markersById) {
                if (m.tripId == null && m.rideSessionId == cleanSession) {
                    candidate[id] = m.copy(
                        tripId = null,
                        rideSessionId = null,
                        isUnassignedFromRevert = true,
                        updatedAt = now
                    )
                    count += 1
                }
            }
            if (count == 0) {
                if (pendingDiscardSessionIds.remove(cleanSession)) {
                    persistPendingDiscardsBestEffortLocked()
                }
                return@synchronized Result.success(0)
            }
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                if (recordPendingCompensation) {
                    pendingDiscardSessionIds.add(cleanSession)
                    persistPendingDiscardsBestEffortLocked()
                }
                return@synchronized Result.failure(e)
            }
            markersById.clear()
            markersById.putAll(candidate)
            if (pendingDiscardSessionIds.remove(cleanSession)) {
                persistPendingDiscardsBestEffortLocked()
            }
            _revision += 1L
            Result.success(count)
        }
        if ((outcome.getOrNull() ?: 0) > 0) onRevisionChanged?.invoke(revision)
        return outcome
    }

    /**
     * Startup recovery & legacy compensation replay governed by [TripDraftCoordinator]:
     * 1. Sessions in [uncertainSessionIds] are NEVER bound, NEVER detached, and NEVER evicted from legacy compensation.
     * 2. Sessions in [archivedTripIds] ALWAYS bind to their formal trip (formal trip wins over stale legacy discard).
     * 3. Sessions in [protectedSessionIds] (active PendingRetry / recoverable draft) are NEVER detached.
     * 4. Only confirmed non-uncertain, non-archived, non-protected sessions in legacy/explicit discard sets are detached
     *    (skipped completely when [hasGlobalUncertainty] is true).
     */
    fun recoverUnboundLiveMarkers(
        archivedTripIds: Set<String>,
        discardedSessionIds: Set<String> = emptySet(),
        protectedSessionIds: Set<String> = emptySet(),
        uncertainSessionIds: Set<String> = emptySet(),
        hasGlobalUncertainty: Boolean = false
    ): Result<RecoveryReport> {
        val outcome: Result<RecoveryReport> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                for (sid in discardedSessionIds) {
                    val clean = sid.trim()
                    if (clean.isNotEmpty()) pendingDiscardSessionIds.add(clean)
                }
                if (discardedSessionIds.isNotEmpty()) {
                    persistPendingDiscardsBestEffortLocked()
                }
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }

            val allDiscarded = LinkedHashSet<String>(pendingDiscardSessionIds)
            for (sid in discardedSessionIds) {
                val clean = sid.trim()
                if (clean.isNotEmpty()) allDiscarded.add(clean)
            }

            val now = nowProvider()
            val candidate = LinkedHashMap(markersById)
            var boundCount = 0
            var detachedCount = 0

            for ((id, m) in markersById) {
                if (m.tripId != null) continue
                val sid = m.rideSessionId?.trim()?.takeIf { it.isNotEmpty() } ?: continue
                when {
                    sid in uncertainSessionIds -> Unit
                    sid in archivedTripIds -> {
                        candidate[id] = m.copy(
                            tripId = sid,
                            rideSessionId = null,
                            isUnassignedFromRevert = false,
                            updatedAt = now
                        )
                        boundCount += 1
                    }
                    sid in protectedSessionIds -> Unit
                    !hasGlobalUncertainty && sid in allDiscarded -> {
                        candidate[id] = m.copy(
                            tripId = null,
                            rideSessionId = null,
                            isUnassignedFromRevert = true,
                            updatedAt = now
                        )
                        detachedCount += 1
                    }
                }
            }

            fun pruneResolvedPendingDiscardsLocked() {
                if (pendingDiscardSessionIds.isEmpty()) return
                val retained = LinkedHashSet<String>()
                for (sid in pendingDiscardSessionIds) {
                    val keepUncertain = sid in uncertainSessionIds ||
                        (hasGlobalUncertainty && sid !in archivedTripIds && sid !in protectedSessionIds)
                    if (keepUncertain) {
                        retained.add(sid)
                    }
                }
                if (retained != pendingDiscardSessionIds) {
                    pendingDiscardSessionIds.clear()
                    pendingDiscardSessionIds.addAll(retained)
                    persistPendingDiscardsBestEffortLocked()
                }
            }

            if (boundCount == 0 && detachedCount == 0) {
                pruneResolvedPendingDiscardsLocked()
                return@synchronized Result.success(RecoveryReport(0, 0))
            }

            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                for (sid in discardedSessionIds) {
                    val clean = sid.trim()
                    if (clean.isNotEmpty() && clean !in archivedTripIds && clean !in protectedSessionIds) {
                        pendingDiscardSessionIds.add(clean)
                    }
                }
                if (discardedSessionIds.isNotEmpty()) {
                    persistPendingDiscardsBestEffortLocked()
                }
                return@synchronized Result.failure(e)
            }

            markersById.clear()
            markersById.putAll(candidate)
            pruneResolvedPendingDiscardsLocked()
            _revision += 1L
            Result.success(RecoveryReport(boundCount = boundCount, detachedCount = detachedCount))
        }
        val report = outcome.getOrNull()
        if (report != null && (report.boundCount > 0 || report.detachedCount > 0)) {
            onRevisionChanged?.invoke(revision)
        }
        return outcome
    }

    fun rebindMarkersForMerge(sourceTripIds: List<String>, mergedTripId: String): Result<Int> {
        val sources = sourceTripIds.map { it.trim() }.filter { it.isNotEmpty() }.toSet()
        val target = mergedTripId.trim()
        if (sources.isEmpty() || target.isEmpty()) return Result.success(0)
        val outcome: Result<Int> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val now = nowProvider()
            val candidate = LinkedHashMap(markersById)
            var count = 0
            for ((id, m) in markersById) {
                if (m.tripId in sources) {
                    candidate[id] = m.copy(
                        tripId = target,
                        rideSessionId = null,
                        isUnassignedFromRevert = false,
                        updatedAt = now
                    )
                    count += 1
                }
            }
            if (count == 0) return@synchronized Result.success(0)
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById.clear()
            markersById.putAll(candidate)
            _revision += 1L
            Result.success(count)
        }
        if ((outcome.getOrNull() ?: 0) > 0) onRevisionChanged?.invoke(revision)
        return outcome
    }

    fun rebindMarkersForSplit(
        sourceTripId: String,
        splitTimestamp: Double,
        firstTripId: String,
        secondTripId: String
    ): Result<Int> {
        val src = sourceTripId.trim()
        if (src.isEmpty() || !splitTimestamp.isFinite()) return Result.success(0)
        val outcome: Result<Int> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val now = nowProvider()
            val candidate = LinkedHashMap(markersById)
            var count = 0
            for ((id, m) in markersById) {
                if (m.tripId == src) {
                    val dest = if (m.timestamp < splitTimestamp) firstTripId else secondTripId
                    candidate[id] = m.copy(
                        tripId = dest,
                        rideSessionId = null,
                        isUnassignedFromRevert = false,
                        updatedAt = now
                    )
                    count += 1
                }
            }
            if (count == 0) return@synchronized Result.success(0)
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById.clear()
            markersById.putAll(candidate)
            _revision += 1L
            Result.success(count)
        }
        if ((outcome.getOrNull() ?: 0) > 0) onRevisionChanged?.invoke(revision)
        return outcome
    }

    fun detachMarkersForRevert(revertedTripIds: Set<String>): Result<Int> {
        if (revertedTripIds.isEmpty()) return Result.success(0)
        val outcome: Result<Int> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val now = nowProvider()
            val candidate = LinkedHashMap(markersById)
            var count = 0
            for ((id, m) in markersById) {
                if (m.tripId in revertedTripIds) {
                    candidate[id] = m.copy(
                        tripId = null,
                        rideSessionId = null,
                        isUnassignedFromRevert = true,
                        updatedAt = now
                    )
                    count += 1
                }
            }
            if (count == 0) return@synchronized Result.success(0)
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById.clear()
            markersById.putAll(candidate)
            _revision += 1L
            Result.success(count)
        }
        if ((outcome.getOrNull() ?: 0) > 0) onRevisionChanged?.invoke(revision)
        return outcome
    }

    // MARK: - Async FIFO Persistence Queue Wrappers

    fun addLiveMarkerAsync(
        rideSessionId: String,
        kind: TripManualMarkerKind,
        timestamp: Double? = null,
        note: String? = null,
        latitude: Double? = null,
        longitude: Double? = null,
        speedKmh: Double? = null,
        powerWatts: Double? = null,
        socPercent: Int? = null,
        voltageV: Double? = null,
        currentA: Double? = null,
        altitudeMeters: Double? = null,
        id: String = UUID.randomUUID().toString(),
        completion: ((Result<TripManualMarker>) -> Unit)? = null
    ) {
        persistenceExecutor.execute {
            val res = addLiveMarker(
                rideSessionId = rideSessionId,
                kind = kind,
                timestamp = timestamp,
                note = note,
                latitude = latitude,
                longitude = longitude,
                speedKmh = speedKmh,
                powerWatts = powerWatts,
                socPercent = socPercent,
                voltageV = voltageV,
                currentA = currentA,
                altitudeMeters = altitudeMeters,
                id = id
            )
            completion?.invoke(res)
        }
    }

    fun addHistoricalMarkerAsync(
        tripId: String,
        kind: TripManualMarkerKind,
        timestamp: Double,
        note: String? = null,
        latitude: Double? = null,
        longitude: Double? = null,
        speedKmh: Double? = null,
        powerWatts: Double? = null,
        socPercent: Int? = null,
        voltageV: Double? = null,
        currentA: Double? = null,
        altitudeMeters: Double? = null,
        elapsedSec: Double? = null,
        id: String = UUID.randomUUID().toString(),
        completion: ((Result<TripManualMarker>) -> Unit)? = null
    ) {
        persistenceExecutor.execute {
            val res = addHistoricalMarker(
                tripId = tripId,
                kind = kind,
                timestamp = timestamp,
                note = note,
                latitude = latitude,
                longitude = longitude,
                speedKmh = speedKmh,
                powerWatts = powerWatts,
                socPercent = socPercent,
                voltageV = voltageV,
                currentA = currentA,
                altitudeMeters = altitudeMeters,
                elapsedSec = elapsedSec,
                id = id
            )
            completion?.invoke(res)
        }
    }

    fun updateMarkerAsync(
        markerId: String,
        kind: TripManualMarkerKind? = null,
        note: String? = null,
        clearNote: Boolean = false,
        completion: ((Result<TripManualMarker>) -> Unit)? = null
    ) {
        persistenceExecutor.execute {
            val res = updateMarker(markerId = markerId, kind = kind, note = note, clearNote = clearNote)
            completion?.invoke(res)
        }
    }

    fun deleteMarkerAsync(
        markerId: String,
        completion: ((Result<Boolean>) -> Unit)? = null
    ) {
        persistenceExecutor.execute {
            val res = deleteMarker(markerId)
            completion?.invoke(res)
        }
    }

    fun reassignMarkerAsync(
        markerId: String,
        toTripId: String,
        completion: ((Result<TripManualMarker>) -> Unit)? = null
    ) {
        persistenceExecutor.execute {
            val res = reassignMarker(markerId, toTripId)
            completion?.invoke(res)
        }
    }

    fun bindRideSessionAsync(
        rideSessionId: String,
        toTripId: String,
        completion: ((Result<Int>) -> Unit)? = null
    ) {
        persistenceExecutor.execute {
            val res = bindRideSession(rideSessionId, toTripId)
            completion?.invoke(res)
        }
    }

    fun detachMarkersForDiscardedSessionAsync(
        rideSessionId: String,
        completion: ((Result<Int>) -> Unit)? = null
    ) {
        persistenceExecutor.execute {
            val res = detachMarkersForDiscardedSession(rideSessionId)
            completion?.invoke(res)
        }
    }

    /**
     * Serializes behind any queued `addLiveMarkerAsync` tasks on `persistenceExecutor`
     * and returns the real persistence outcome synchronously (for transactional coordinator hooks).
     * Defaults [recordPendingCompensation] = false because [TripDraftCoordinator] is the single durable authority.
     */
    fun detachMarkersForDiscardedSessionBarrier(
        rideSessionId: String,
        recordPendingCompensation: Boolean = false
    ): Result<Int> {
        return try {
            persistenceExecutor.submit<Result<Int>> {
                detachMarkersForDiscardedSession(
                    rideSessionId = rideSessionId,
                    recordPendingCompensation = recordPendingCompensation
                )
            }.get()
        } catch (t: Throwable) {
            Result.failure(t)
        }
    }

    /**
     * Serializes behind any queued `addLiveMarkerAsync` tasks on `persistenceExecutor`
     * and binds markers to the formally archived trip synchronously.
     */
    fun bindRideSessionBarrier(rideSessionId: String, tripId: String): Result<Int> {
        return try {
            persistenceExecutor.submit<Result<Int>> {
                bindRideSession(rideSessionId, tripId)
            }.get()
        } catch (t: Throwable) {
            Result.failure(t)
        }
    }

    fun recoverUnboundLiveMarkersBarrier(
        archivedTripIds: Set<String>,
        discardedSessionIds: Set<String> = emptySet(),
        protectedSessionIds: Set<String> = emptySet(),
        uncertainSessionIds: Set<String> = emptySet(),
        hasGlobalUncertainty: Boolean = false
    ): Result<RecoveryReport> {
        return try {
            persistenceExecutor.submit<Result<RecoveryReport>> {
                recoverUnboundLiveMarkers(
                    archivedTripIds = archivedTripIds,
                    discardedSessionIds = discardedSessionIds,
                    protectedSessionIds = protectedSessionIds,
                    uncertainSessionIds = uncertainSessionIds,
                    hasGlobalUncertainty = hasGlobalUncertainty
                )
            }.get()
        } catch (t: Throwable) {
            Result.failure(t)
        }
    }

    fun recoverUnboundLiveMarkersAsync(
        archivedTripIds: Set<String>,
        discardedSessionIds: Set<String> = emptySet(),
        protectedSessionIds: Set<String> = emptySet(),
        uncertainSessionIds: Set<String> = emptySet(),
        hasGlobalUncertainty: Boolean = false,
        completion: ((Result<RecoveryReport>) -> Unit)? = null
    ) {
        persistenceExecutor.execute {
            val res = recoverUnboundLiveMarkers(
                archivedTripIds = archivedTripIds,
                discardedSessionIds = discardedSessionIds,
                protectedSessionIds = protectedSessionIds,
                uncertainSessionIds = uncertainSessionIds,
                hasGlobalUncertainty = hasGlobalUncertainty
            )
            completion?.invoke(res)
        }
    }

    // MARK: - Bundle Import / Export

    fun exportBundle(): TripManualMarkerBundle = synchronized(lock) {
        TripManualMarkerBundle(
            schemaVersion = TripManualMarkerBundle.CURRENT_SCHEMA_VERSION,
            exportedAt = nowProvider(),
            markers = markersById.values.sortedBy { it.timestamp }
        )
    }

    fun exportJson(): String = encodeBundle(exportBundle())

    fun importBundle(bundle: TripManualMarkerBundle, replaceExisting: Boolean = false): Result<Int> {
        if (bundle.schemaVersion < 1) {
            return Result.failure(MarkerStoreError.InvalidBundle("不支持的 schemaVersion=${bundle.schemaVersion}"))
        }
        val seenIds = HashSet<String>()
        for (m in bundle.markers) {
            if (m.id.isBlank() || !m.timestamp.isFinite()) {
                return Result.failure(MarkerStoreError.InvalidBundle("包含无效 ID 或时间戳"))
            }
            if (!seenIds.add(m.id)) {
                return Result.failure(MarkerStoreError.InvalidBundle("包含重复打点 ID：${m.id}"))
            }
        }
        val outcome: Result<Int> = synchronized(lock) {
            if (_storageState !is StorageState.Healthy) {
                return@synchronized Result.failure(MarkerStoreError.StorageBlocked(_storageState))
            }
            val candidate = if (replaceExisting) LinkedHashMap() else LinkedHashMap(markersById)
            var imported = 0
            for (m in bundle.markers) {
                val existing = candidate[m.id]
                if (existing == null || m.updatedAt >= existing.updatedAt) {
                    candidate[m.id] = m
                    imported += 1
                }
            }
            try {
                persistCandidateLocked(candidate)
            } catch (e: MarkerStoreError) {
                return@synchronized Result.failure(e)
            }
            markersById.clear()
            markersById.putAll(candidate)
            _revision += 1L
            Result.success(imported)
        }
        if (outcome.isSuccess) onRevisionChanged?.invoke(revision)
        return outcome
    }

    fun importJson(json: String, replaceExisting: Boolean = false): Result<Int> {
        val bundle = decodeBundleStrict(json).getOrElse { return Result.failure(it) }
        return importBundle(bundle, replaceExisting = replaceExisting)
    }

    // MARK: - Internal Disk Codec & Fail-Closed Loader

    private fun reloadFromDiskLocked() {
        markersById.clear()
        pendingDiscardSessionIds.clear()
        loadPendingDiscardsBestEffortLocked()

        val bytes = try {
            fileSystem.readData(storageFile)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                _storageState = StorageState.Healthy
            } else {
                val err = TripPersistenceError.classify(t)
                _storageState = StorageState.ReadFailed(err.userFacingMessage)
            }
            return
        }

        if (bytes.isEmpty()) {
            _storageState = StorageState.Corrupted("manual_markers.json 为 0 字节空文件")
            return
        }

        val rawText = runCatching { String(bytes, Charsets.UTF_8) }.getOrNull()
        if (rawText == null || rawText.isBlank()) {
            _storageState = StorageState.Corrupted("manual_markers.json 编码无效或空白")
            return
        }

        val decoded = decodeBundleStrict(rawText)
        decoded.fold(
            onSuccess = { bundle ->
                for (m in bundle.markers) {
                    markersById[m.id] = m
                }
                _storageState = StorageState.Healthy
            },
            onFailure = { err ->
                val reason = (err as? MarkerStoreError.InvalidBundle)?.reason ?: (err.message ?: "JSON 解析失败")
                _storageState = StorageState.Corrupted(reason)
            }
        )
    }

    private fun loadPendingDiscardsBestEffortLocked() {
        val bytes = try {
            fileSystem.readData(pendingDiscardsFile)
        } catch (_: Throwable) {
            return
        }
        if (bytes.isEmpty()) return
        val raw = runCatching { String(bytes, Charsets.UTF_8) }.getOrNull() ?: return
        val obj = runCatching { MiniJson.parseObject(raw) }.getOrNull() ?: return
        val list = obj["sessionIds"] as? List<*> ?: return
        for (item in list) {
            val sid = (item as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: continue
            pendingDiscardSessionIds.add(sid)
        }
    }

    private fun persistPendingDiscardsBestEffortLocked() {
        runCatching {
            if (pendingDiscardSessionIds.isEmpty()) {
                if (fileSystem.fileExists(pendingDiscardsFile)) {
                    fileSystem.removeItem(pendingDiscardsFile)
                }
            } else {
                fileSystem.createDirectory(storageDir, fileProtection = true)
                val map = LinkedHashMap<String, Any?>()
                map["schemaVersion"] = 1
                map["sessionIds"] = pendingDiscardSessionIds.toList()
                val json = MiniJson.stringify(map)
                fileSystem.writeAtomic(json.toByteArray(Charsets.UTF_8), pendingDiscardsFile, fileProtection = true)
            }
        }
    }

    @Throws(MarkerStoreError::class)
    private fun persistCandidateLocked(candidate: Map<String, TripManualMarker>) {
        if (_storageState !is StorageState.Healthy) {
            throw MarkerStoreError.StorageBlocked(_storageState)
        }
        val bundle = TripManualMarkerBundle(
            schemaVersion = TripManualMarkerBundle.CURRENT_SCHEMA_VERSION,
            exportedAt = nowProvider(),
            markers = candidate.values.sortedWith(compareBy<TripManualMarker> { it.timestamp }.thenBy { it.createdAt })
        )
        val json = encodeBundle(bundle)
        try {
            fileSystem.createDirectory(storageDir, fileProtection = true)
            fileSystem.writeAtomic(json.toByteArray(Charsets.UTF_8), storageFile, fileProtection = true)
        } catch (t: Throwable) {
            throw MarkerStoreError.PersistenceFailed(TripPersistenceError.classify(t))
        }
    }

    companion object {
        const val STORAGE_FILE_NAME: String = "manual_markers.json"
        const val PENDING_DISCARDS_FILE_NAME: String = "manual_markers_pending_discards.json"
        const val DEFAULT_DEBOUNCE_INTERVAL_SEC: Double = 1.5

        internal fun encodeBundle(bundle: TripManualMarkerBundle): String {
            val root = LinkedHashMap<String, Any?>()
            root["schemaVersion"] = bundle.schemaVersion
            root["exportedAt"] = bundle.exportedAt
            root["markers"] = bundle.markers.map { m ->
                val obj = LinkedHashMap<String, Any?>()
                obj["id"] = m.id
                if (m.tripId != null) obj["tripId"] = m.tripId
                if (m.rideSessionId != null) obj["rideSessionId"] = m.rideSessionId
                obj["timestamp"] = m.timestamp
                obj["kind"] = m.kind.rawValue
                if (m.note != null) obj["note"] = m.note
                if (m.latitude != null) obj["latitude"] = m.latitude
                if (m.longitude != null) obj["longitude"] = m.longitude
                if (m.speedKmh != null) obj["speedKmh"] = m.speedKmh
                if (m.powerWatts != null) obj["powerWatts"] = m.powerWatts
                if (m.socPercent != null) obj["socPercent"] = m.socPercent
                if (m.voltageV != null) obj["voltageV"] = m.voltageV
                if (m.currentA != null) obj["currentA"] = m.currentA
                if (m.altitudeMeters != null) obj["altitudeMeters"] = m.altitudeMeters
                m.elapsedSec?.takeIf { it.isFinite() && it >= 0.0 }?.let { obj["elapsedSec"] = it }
                obj["createdAt"] = m.createdAt
                obj["updatedAt"] = m.updatedAt
                obj["isHistoricalManual"] = m.isHistoricalManual
                obj["isUnassignedFromRevert"] = m.isUnassignedFromRevert
                obj
            }
            return MiniJson.stringify(root)
        }

        @Suppress("UNCHECKED_CAST")
        internal fun decodeBundleStrict(raw: String): Result<TripManualMarkerBundle> {
            val root = try {
                TripJsonCodec.parseJsonObjectStrict(raw)
            } catch (t: Throwable) {
                return Result.failure(MarkerStoreError.InvalidBundle("JSON 语法错误：${t.message}"))
            }

            val schemaVersion = (root["schemaVersion"] as? Number)?.toInt()
                ?: return Result.failure(MarkerStoreError.InvalidBundle("缺少 schemaVersion"))
            if (schemaVersion < 1) {
                return Result.failure(MarkerStoreError.InvalidBundle("无效 schemaVersion=$schemaVersion"))
            }

            val exportedAt = (root["exportedAt"] as? Number)?.toDouble()?.takeIf { it.isFinite() } ?: 0.0
            val rawMarkers = root["markers"] as? List<Any?>
                ?: return Result.failure(MarkerStoreError.InvalidBundle("缺少 markers 数组"))

            val seenIds = HashSet<String>(rawMarkers.size)
            val markers = ArrayList<TripManualMarker>(rawMarkers.size)
            for ((idx, item) in rawMarkers.withIndex()) {
                val obj = item as? Map<String, Any?>
                    ?: return Result.failure(MarkerStoreError.InvalidBundle("markers[$idx] 不是合法对象"))
                val id = (obj["id"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: return Result.failure(MarkerStoreError.InvalidBundle("markers[$idx] 缺少有效 id"))
                if (!seenIds.add(id)) {
                    return Result.failure(MarkerStoreError.InvalidBundle("检测到重复打点 ID：$id"))
                }
                val ts = (obj["timestamp"] as? Number)?.toDouble()?.takeIf { it.isFinite() }
                    ?: return Result.failure(MarkerStoreError.InvalidBundle("markers[$idx] 缺少有效 timestamp"))
                val kindRaw = obj["kind"] as? String
                val kind = TripManualMarkerKind.fromRawValue(kindRaw)
                    ?: return Result.failure(MarkerStoreError.InvalidBundle("markers[$idx] 无效 kind=$kindRaw"))

                val createdAt = (obj["createdAt"] as? Number)?.toDouble()?.takeIf { it.isFinite() } ?: ts
                val updatedAt = (obj["updatedAt"] as? Number)?.toDouble()?.takeIf { it.isFinite() } ?: createdAt
                val elapsedSec = (obj["elapsedSec"] as? Number)?.toDouble()?.takeIf { it.isFinite() && it >= 0.0 }
                val isHistoricalManual = (obj["isHistoricalManual"] as? Boolean) ?: false
                val isUnassignedFromRevert = (obj["isUnassignedFromRevert"] as? Boolean) ?: false

                markers.add(
                    TripManualMarker(
                        id = id,
                        tripId = (obj["tripId"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
                        rideSessionId = (obj["rideSessionId"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
                        timestamp = ts,
                        kind = kind,
                        note = (obj["note"] as? String)?.trim()?.takeIf { it.isNotEmpty() },
                        latitude = (obj["latitude"] as? Number)?.toDouble()?.takeIf { it.isFinite() },
                        longitude = (obj["longitude"] as? Number)?.toDouble()?.takeIf { it.isFinite() },
                        speedKmh = (obj["speedKmh"] as? Number)?.toDouble()?.takeIf { it.isFinite() },
                        powerWatts = (obj["powerWatts"] as? Number)?.toDouble()?.takeIf { it.isFinite() },
                        socPercent = (obj["socPercent"] as? Number)?.toInt(),
                        voltageV = (obj["voltageV"] as? Number)?.toDouble()?.takeIf { it.isFinite() },
                        currentA = (obj["currentA"] as? Number)?.toDouble()?.takeIf { it.isFinite() },
                        altitudeMeters = (obj["altitudeMeters"] as? Number)?.toDouble()?.takeIf { it.isFinite() },
                        elapsedSec = elapsedSec,
                        createdAt = createdAt,
                        updatedAt = updatedAt,
                        isHistoricalManual = isHistoricalManual,
                        isUnassignedFromRevert = isUnassignedFromRevert
                    )
                )
            }

            return Result.success(
                TripManualMarkerBundle(
                    schemaVersion = schemaVersion,
                    exportedAt = exportedAt,
                    markers = markers
                )
            )
        }
    }
}
