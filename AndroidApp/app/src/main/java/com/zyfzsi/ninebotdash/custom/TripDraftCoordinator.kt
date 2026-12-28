// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong

/** Atomic metadata snapshot persisted in `CustomTrips/Drafts/<sessionId>/meta.json`. */
data class TripDraftMeta(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val sessionId: String,
    val startedAt: Double,
    val lastActiveWallTimestamp: Double,
    val accumulatedActiveDurationSec: Double,
    val distanceKm: Double,
    val consumedWh: Double,
    val regenWh: Double,
    val maxSpeedKmh: Double,
    val peakPowerWatts: Double,
    val peakRegenWatts: Double,
    val peakDischargeCurrentA: Double = 0.0,
    val peakChargeCurrentA: Double = 0.0,
    val maxCellDeltaMv: Int? = null,
    val maxCellTempC: Double? = null,
    val maxMosTempC: Double? = null,
    val vehicleOdometerCheckDeltaKm: Double = 0.0,
    val deviceId: String? = null,
    val vehicleKey: String? = null,
    val checkpointSequence: Int
) {
    val isValid: Boolean
        get() {
            if (schemaVersion < 1) return false
            if (sessionId.trim().isEmpty()) return false
            if (!startedAt.isFinite() || startedAt <= 0.0) return false
            if (!lastActiveWallTimestamp.isFinite() || lastActiveWallTimestamp < startedAt) return false
            if (!accumulatedActiveDurationSec.isFinite() || accumulatedActiveDurationSec < 0.0) return false
            if (!distanceKm.isFinite() || distanceKm < 0.0) return false
            if (!consumedWh.isFinite() || consumedWh < 0.0) return false
            if (!regenWh.isFinite() || regenWh < 0.0) return false
            if (!maxSpeedKmh.isFinite() || maxSpeedKmh < 0.0) return false
            if (!peakPowerWatts.isFinite() || peakPowerWatts < 0.0) return false
            if (!peakRegenWatts.isFinite() || peakRegenWatts < 0.0) return false
            if (!peakDischargeCurrentA.isFinite() || peakDischargeCurrentA < 0.0) return false
            if (!peakChargeCurrentA.isFinite() || peakChargeCurrentA < 0.0) return false
            if (!vehicleOdometerCheckDeltaKm.isFinite() || vehicleOdometerCheckDeltaKm < 0.0) return false
            if (checkpointSequence < 0) return false
            return true
        }

    fun makeArchiveSummary(reason: String = "crash_recovery"): CustomTripArchiveSummary {
        val duration = max(1.0, accumulatedActiveDurationSec)
        val avgSpeed = (distanceKm / duration) * 3600.0
        val netWh = max(0.0, consumedWh - regenWh)
        val avgWhPerKm: Double? = if (distanceKm >= 0.1) {
            when {
                netWh > 0.01 -> netWh / distanceKm
                consumedWh > 0.01 -> consumedWh / distanceKm
                else -> null
            }
        } else {
            null
        }
        return CustomTripArchiveSummary(
            id = sessionId,
            startedAt = startedAt,
            endedAt = max(startedAt, lastActiveWallTimestamp),
            distanceKm = distanceKm,
            durationSec = duration,
            maxSpeedKmh = maxSpeedKmh,
            avgSpeedKmh = avgSpeed,
            peakPowerWatts = peakPowerWatts,
            peakRegenWatts = peakRegenWatts,
            consumedWh = consumedWh,
            regenWh = regenWh,
            avgWhPerKm = avgWhPerKm,
            maxCellDeltaMv = maxCellDeltaMv,
            maxCellTempC = maxCellTempC,
            maxMosTempC = maxMosTempC,
            archiveReason = reason,
            vehicleKey = vehicleKey
        )
    }

    companion object {
        const val CURRENT_SCHEMA_VERSION: Int = 1
    }
}

/** UI-facing model for an unarchived crash-recovery draft discovered on startup. */
data class RecoverableTripDraft(
    val sessionId: String,
    val meta: TripDraftMeta,
    val trackPointCount: Int,
    val actualMaxSequence: Int,
    val hadCorruptedTrackTail: Boolean
) {
    val id: String get() = sessionId
    val startedAt: Double get() = meta.startedAt
    val distanceKm: Double get() = meta.distanceKm
    val durationSec: Double get() = max(1.0, meta.accumulatedActiveDurationSec)
}

/**
 * Immutable pending-retry record persisted in `CustomTrips/PendingRetries/<sessionId>.json`
 * (or held in memory when disk is completely unwritable).
 */
data class PendingRetryTripRecord(
    val trip: RecordedTrip,
    val frozenPacket: FrozenTripArchivePacket? = null,
    val retryCount: Int = 0,
    val lastErrorMessage: String,
    val createdAt: Double = System.currentTimeMillis() / 1000.0,
    val lastAttemptAt: Double = System.currentTimeMillis() / 1000.0
) {
    val id: String get() = frozenPacket?.sessionId ?: trip.id
}

/** Diagnostic record of a corrupted file moved to `CustomTrips/Quarantine/`. */
data class QuarantinedTripArtifact(
    val originalFileName: String,
    val quarantinedFile: File,
    val reason: String
)

/** Result of parsing `track.jsonl` with strict line-by-line JSON & sequence verification. */
data class TrackJSONLParseResult(
    val points: List<SequencedTripTrackPoint>,
    val maxValidSequence: Int,
    val validByteLength: Long,
    val hadCorruptedTail: Boolean
)

/** Snapshot of coordinator state published to UI / store layers. */
data class TripPersistenceCoordinatorState(
    val recoverableDrafts: List<RecoverableTripDraft> = emptyList(),
    val pendingFailedTrips: List<PendingRetryTripRecord> = emptyList(),
    val quarantinedArtifacts: List<QuarantinedTripArtifact> = emptyList(),
    val lastErrorMessage: String? = null
)

/**
 * Outcome of unified formal trip deletion through [TripDraftCoordinator].
 * Explicitly surfaces whether auxiliary files (`PendingRetries` / `Drafts`) failed to clean up
 * and whether a persistent deletion tombstone remains on disk to prevent resurrection on restart.
 */
data class TripDeletionOutcome(
    val sessionId: String,
    val auxiliaryCleanupError: TripPersistenceError? = null,
    val tombstonePersisted: Boolean = false
)

/**
 * Two-phase cloud deletion transaction hooks registered by [TripCloudFolderManager].
 * Guarantees that cloud-sync deletion intent is durably prepared BEFORE local deletion starts,
 * committed after local deletion succeeds, or rolled back if local deletion fails.
 */
class CloudDeletionTransactionHooks(
    val begin: (sessionId: String) -> TripDeleteTransactionContext,
    val prepare: (context: TripDeleteTransactionContext) -> Unit,
    val commit: (context: TripDeleteTransactionContext) -> Unit,
    val rollback: (context: TripDeleteTransactionContext) -> Unit,
    val releaseActive: ((context: TripDeleteTransactionContext) -> Unit)? = null
) {
    /** Backward-compatible 3-lambda constructor for legacy callers/tests without explicit binding state. */
    constructor(
        prepare: (sessionId: String) -> Unit,
        commit: (sessionId: String) -> Unit,
        rollback: (sessionId: String) -> Unit
    ) : this(
        begin = { sessionId ->
            TripDeleteTransactionContext(sessionId = sessionId, scopeId = null, bindingEpoch = 0L)
        },
        prepare = { ctx -> prepare(ctx.sessionId) },
        commit = { ctx -> commit(ctx.sessionId) },
        rollback = { ctx -> rollback(ctx.sessionId) },
        releaseActive = null
    )
}

/** Result returned by unified startup recovery arbitration. */
data class TripRecoveryReport(
    val autoRecoveredTripIds: List<String>,
    val cleanedRedundantSessionIds: List<String>,
    val recoverableDrafts: List<RecoverableTripDraft>,
    val pendingFailedTrips: List<PendingRetryTripRecord>,
    val quarantinedArtifacts: List<QuarantinedTripArtifact>,
    val errors: List<String> = emptyList(),
    val validFormalTripIds: Set<String> = emptySet(),
    val uncertainSessionIds: Set<String> = emptySet(),
    val hasGlobalUncertainty: Boolean = false
)

/** Configuration for [TripDraftCoordinator]. */
data class TripDraftCoordinatorConfig(
    val flushIntervalSec: Double = 15.0,
    val flushPointThreshold: Int = 30,
    val retryBackoffIntervalsSec: List<Double> = listOf(2.0, 5.0, 15.0),
    val draftFlushFailureBackoffSec: List<Double> = listOf(5.0, 15.0, 30.0),
    val maxAutoRetries: Int = 3,
    val minimumRecoverableDistanceKm: Double = TripRecorderStore.DEFAULT_MINIMUM_DISTANCE_KM
) {
    val effectiveFlushIntervalSec: Double = max(0.05, flushIntervalSec)
    val effectiveFlushPointThreshold: Int = max(1, flushPointThreshold)
    val effectiveMaxAutoRetries: Int = max(0, maxAutoRetries)
    val effectiveMinimumRecoverableDistanceKm: Double = max(0.0, minimumRecoverableDistanceKm)
}

/**
 * Coordinates periodic crash-safe draft persistence, bounded memory release,
 * unified startup recovery arbitration, archive merging (>20,000 points), and save-failure retries.
 *
 * Exact 1:1 port of iOS `TripDraftCoordinator` (Stage 2A Rev 5 Follow-up).
 *
 * Threading guarantee:
 * - **Zero disk I/O on the main thread or inside [CustomRideSessionHub]'s lock.**
 * - All disk operations execute serially on [ioExecutor] (single-threaded daemon executor).
 */
/** Outcome of a best-effort lifecycle flush triggered by Activity/Service callbacks. */
enum class LifecycleFlushResult {
    FLUSHED,
    NO_ACTIVE_DRAFT,
    DEDUPLICATED,
    TIMED_OUT,
    FAILED
}

/**
 * Unified gateway for `reset_trip` across UI controls (`CustomRootScreen`, `MainScreen`)
 * and LAN HTTP `/api/action?name=reset_trip` (`DashboardRuntime`).
 *
 * Guarantees that every `reset_trip` invocation archives the active ride once with
 * `reason = ARCHIVE_REASON_RESET_TRIP` ("reset_trip") before resetting trip counters,
 * preventing duplicate archives or bypassed HTTP resets.
 */
class UnifiedTripResetGateway(
    private val archiveBeforeReset: (reason: String) -> FrozenTripArchivePacket?,
    private val performCounterReset: () -> Unit
) {
    private val resetLock = Any()

    fun resetTrip(): FrozenTripArchivePacket? = synchronized(resetLock) {
        val archivedPacket = archiveBeforeReset(ARCHIVE_REASON_RESET_TRIP)
        performCounterReset()
        archivedPacket
    }

    /** Handles LAN HTTP `/api/action?name=...` requests; returns `true` if handled. */
    fun handleHttpAction(action: String): Boolean {
        if (action != HTTP_ACTION_RESET_TRIP) return false
        resetTrip()
        return true
    }

    companion object {
        const val HTTP_ACTION_RESET_TRIP = "reset_trip"
        const val ARCHIVE_REASON_RESET_TRIP = "reset_trip"
    }
}

class TripDraftCoordinator(
    private val sessionHub: CustomRideSessionHub,
    private val recorderStore: TripRecorderStore,
    private val config: TripDraftCoordinatorConfig = TripDraftCoordinatorConfig(),
    private val monotonicMillisProvider: () -> Long = { System.nanoTime() / 1_000_000L }
) {
    private val fileSystem: TripFileSystem = recorderStore.underlyingFileSystem

    private val ioExecutor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "NinebotDash-TripDraftIO").apply {
            isDaemon = true
        }
    }

    // State accessed exclusively on `ioExecutor`
    private var periodicFuture: ScheduledFuture<*>? = null
    private val lastFlushBySessionId = HashMap<String, Double>()
    private val diskTrackWatermarkBySessionId = HashMap<String, Int>()
    private val validatedTrackFileSessionIds = HashSet<String>()
    private val draftNeedsDiskRescanSessionIds = HashSet<String>()
    private val draftFlushFailureCountBySessionId = HashMap<String, Int>()
    private val draftFlushNextAllowedAtBySessionId = HashMap<String, Double>()
    private val pendingRetryRecordsBySessionId = HashMap<String, PendingRetryTripRecord>()
    private val recoverableDraftsBySessionId = HashMap<String, RecoverableTripDraft>()
    private val quarantinedArtifacts = mutableListOf<QuarantinedTripArtifact>()
    private val archivedSuccessSessionIds = HashSet<String>()
    private val uncertainHighPrioritySessionIds = HashSet<String>()
    private val activeRetryFutures = HashMap<String, ScheduledFuture<*>>()
    private var lastErrorMessage: String? = null

    // Thread-safe lifecycle flush coalescing / deduplication state
    private val lifecycleFlushLock = Any()
    private var inFlightLifecycleFlushFuture: Future<LifecycleFlushResult>? = null
    private var inFlightLifecycleFlushTimedOut: Boolean = false
    private var lastLifecycleFlushCompletedAtMs: Long = Long.MIN_VALUE
    private var lastLifecycleFlushSessionId: String? = null

    // Thread-safe callbacks guarded by `callbackLock`
    private val callbackLock = Any()
    private var _onStateChanged: ((TripPersistenceCoordinatorState) -> Unit)? = null
    private var _onTripSaved: ((RecordedTrip) -> Unit)? = null
    private var _onDraftDiscarded: ((String) -> Unit)? = null
    private var _markerDetachHook: ((String) -> Result<Int>)? = null
    private var _cloudDeletionHooks: CloudDeletionTransactionHooks? = null

    val draftsRootDir: File get() = File(recorderStore.storageDir, "Drafts")
    val pendingRetriesRootDir: File get() = File(recorderStore.storageDir, "PendingRetries")
    val deletedMarkersRootDir: File get() = File(recorderStore.storageDir, "Deleted")
    val draftDiscardsRootDir: File get() = File(recorderStore.storageDir, "DraftDiscards")

    fun deletedMarkerFile(sessionId: String): File = File(deletedMarkersRootDir, "$sessionId.deleted")
    fun draftDiscardMarkerFile(sessionId: String): File = File(draftDiscardsRootDir, "$sessionId.draftdiscard")
    fun draftDirectory(sessionId: String): File = File(draftsRootDir, sessionId)
    fun draftMetaFile(sessionId: String): File = File(draftDirectory(sessionId), "meta.json")
    fun draftTrackFile(sessionId: String): File = File(draftDirectory(sessionId), "track.jsonl")
    fun pendingRetryFile(sessionId: String): File = File(pendingRetriesRootDir, "$sessionId.json")

    fun setOnStateChanged(handler: ((TripPersistenceCoordinatorState) -> Unit)?) {
        synchronized(callbackLock) { _onStateChanged = handler }
    }

    fun setOnTripSaved(handler: ((RecordedTrip) -> Unit)?) {
        synchronized(callbackLock) { _onTripSaved = handler }
    }

    fun setOnDraftDiscarded(handler: ((String) -> Unit)?) {
        synchronized(callbackLock) { _onDraftDiscarded = handler }
    }

    /**
     * F04: Synchronous transactional hook invoked BEFORE removing `Deleted/<sessionId>.deleted`
     * on whole-trip discard, short-trip discard, orphan-draft discard, and startup Step-0 recovery.
     * NEVER invoked when formal trip or independent pending retry is preserved.
     */
    fun setMarkerDetachHook(handler: ((String) -> Result<Int>)?) {
        synchronized(callbackLock) { _markerDetachHook = handler }
    }

    private fun detachMarkersIfHookedOnIOQueue(sessionId: String): TripPersistenceError? {
        val hook = synchronized(callbackLock) { _markerDetachHook } ?: return null
        val res = try {
            hook(sessionId)
        } catch (t: Throwable) {
            return TripPersistenceError.classify(t)
        }
        val err = res.exceptionOrNull() ?: return null
        return TripPersistenceError.classify(err)
    }

    fun setCloudDeletionTransactionHooks(hooks: CloudDeletionTransactionHooks?) {
        synchronized(callbackLock) { _cloudDeletionHooks = hooks }
    }

    /** Attaches periodic draft hooks to [sessionHub] and starts the background flush timer. */
    fun startMonitoring() {
        sessionHub.setOnSessionDirty { sessionId, unflushedCount ->
            handleSessionDirty(sessionId = sessionId, unflushedCount = unflushedCount)
        }
        sessionHub.setOnShortSessionDiscarded { sessionId ->
            discardDraftAsync(sessionId = sessionId) { res ->
                if (res.isSuccess) {
                    synchronized(callbackLock) { _onDraftDiscarded }?.invoke(sessionId)
                }
            }
        }
        ioExecutor.execute {
            startPeriodicTimerOnIOQueue()
        }
    }

    /** Stops periodic timer and detaches hub dirty callbacks. */
    fun stopMonitoring() {
        sessionHub.setOnSessionDirty(null)
        sessionHub.setOnShortSessionDiscarded(null)
        ioExecutor.execute {
            periodicFuture?.cancel(false)
            periodicFuture = null
            for (future in activeRetryFutures.values) {
                future.cancel(false)
            }
            activeRetryFutures.clear()
        }
    }

    /** Returns a snapshot of current coordinator state (recoverable drafts, pending retries, errors). */
    fun currentState(): TripPersistenceCoordinatorState =
        ioExecutor.submit<TripPersistenceCoordinatorState> { makeStateSnapshotOnIOQueue() }.get()

    /** Clears the current user-facing error banner message without discarding pending retries or drafts. */
    fun dismissErrorBanner() {
        ioExecutor.execute {
            lastErrorMessage = null
            emitStateOnIOQueue()
        }
    }

    // MARK: - Periodic & Lifecycle Draft Flushing

    private fun handleSessionDirty(sessionId: String, unflushedCount: Int) {
        val now = System.currentTimeMillis() / 1000.0
        ioExecutor.execute {
            val lastFlush = lastFlushBySessionId[sessionId] ?: 0.0
            val shouldFlush = unflushedCount >= config.effectiveFlushPointThreshold ||
                (now - lastFlush) >= config.effectiveFlushIntervalSec
            if (shouldFlush) {
                flushActiveDraftOnIOQueue(nowSec = now)
            }
        }
    }

    private fun startPeriodicTimerOnIOQueue() {
        periodicFuture?.cancel(false)
        val intervalMs = max(50L, (config.effectiveFlushIntervalSec * 1000.0).roundToLong())
        periodicFuture = ioExecutor.scheduleAtFixedRate(
            {
                runCatching {
                    flushActiveDraftOnIOQueue(nowSec = System.currentTimeMillis() / 1000.0)
                }
            },
            intervalMs,
            intervalMs,
            TimeUnit.MILLISECONDS
        )
    }

    private fun submitOrReuseLifecycleFlush(
        dedupWindowMs: Long
    ): Pair<Future<LifecycleFlushResult>?, LifecycleFlushResult?> {
        synchronized(lifecycleFlushLock) {
            val existing = inFlightLifecycleFlushFuture
            if (existing != null && !existing.isDone) {
                return if (inFlightLifecycleFlushTimedOut) {
                    null to LifecycleFlushResult.DEDUPLICATED
                } else {
                    existing to null
                }
            }
            val currentSid = sessionHub.currentSessionId
                ?: return null to LifecycleFlushResult.NO_ACTIVE_DRAFT

            val nowMs = monotonicMillisProvider()
            if (dedupWindowMs > 0L &&
                lastLifecycleFlushSessionId == currentSid &&
                sessionHub.inMemoryTrackPointCount == 0 &&
                lastLifecycleFlushCompletedAtMs != Long.MIN_VALUE &&
                (nowMs - lastLifecycleFlushCompletedAtMs) in 0L until dedupWindowMs
            ) {
                return null to LifecycleFlushResult.DEDUPLICATED
            }

            val future = ioExecutor.submit<LifecycleFlushResult> {
                val result = runCatching {
                    val ok = flushActiveDraftOnIOQueue(nowSec = System.currentTimeMillis() / 1000.0)
                    when {
                        ok -> LifecycleFlushResult.FLUSHED
                        sessionHub.currentSessionId == null -> LifecycleFlushResult.NO_ACTIVE_DRAFT
                        else -> LifecycleFlushResult.FAILED
                    }
                }.getOrElse { LifecycleFlushResult.FAILED }
                synchronized(lifecycleFlushLock) {
                    if (result == LifecycleFlushResult.FLUSHED) {
                        lastLifecycleFlushCompletedAtMs = monotonicMillisProvider()
                        lastLifecycleFlushSessionId = currentSid
                    }
                    inFlightLifecycleFlushFuture = null
                    inFlightLifecycleFlushTimedOut = false
                }
                result
            }
            inFlightLifecycleFlushFuture = future
            inFlightLifecycleFlushTimedOut = false
            return future to null
        }
    }

    /**
     * Non-blocking lifecycle flush entry point (safe to call from main thread in
     * Activity `onPause` / `onStop`). Coalesces rapid triggers with [flushActiveDraftBestEffort].
     */
    fun flushActiveDraftAsync(completion: ((Boolean) -> Unit)? = null) {
        val (future, immediate) = submitOrReuseLifecycleFlush(DEFAULT_LIFECYCLE_FLUSH_DEDUP_WINDOW_MS)
        if (completion == null) return
        if (immediate != null) {
            ioExecutor.execute {
                completion(immediate == LifecycleFlushResult.FLUSHED || immediate == LifecycleFlushResult.DEDUPLICATED)
            }
            return
        }
        ioExecutor.execute {
            val ok = runCatching { future!!.get() == LifecycleFlushResult.FLUSHED }.getOrDefault(false)
            completion(ok)
        }
    }

    /**
     * Best-effort bounded-timeout lifecycle flush for Foreground Service `onTaskRemoved()` / `onDestroy()`.
     * Executes on the single-threaded serial [ioExecutor], coalesces/deduplicates rapid duplicate
     * triggers (`onPause` -> `onStop` -> `onTaskRemoved` -> `onDestroy`) within [dedupWindowMs],
     * and bounds wait time to [timeoutMs] so the main thread never ANRs.
     *
     * Android platform limitation: `SIGKILL`, system Force Stop, LMK kill, or sudden power loss
     * do not invoke `onTaskRemoved()` or `onDestroy()`. Those cases are protected by periodic
     * draft flushes, Activity `onPause`/`onStop` flushes, and cold-start crash recovery.
     */
    fun flushActiveDraftBestEffort(
        timeoutMs: Long = DEFAULT_LIFECYCLE_FLUSH_TIMEOUT_MS,
        dedupWindowMs: Long = DEFAULT_LIFECYCLE_FLUSH_DEDUP_WINDOW_MS
    ): LifecycleFlushResult {
        val (future, immediate) = submitOrReuseLifecycleFlush(dedupWindowMs)
        if (immediate != null) return immediate
        val effectiveTimeoutMs = max(1L, timeoutMs)
        return try {
            future!!.get(effectiveTimeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: TimeoutException) {
            synchronized(lifecycleFlushLock) {
                if (inFlightLifecycleFlushFuture === future) {
                    inFlightLifecycleFlushTimedOut = true
                }
            }
            LifecycleFlushResult.TIMED_OUT
        } catch (_: Throwable) {
            LifecycleFlushResult.FAILED
        }
    }

    /** Synchronous flush helper intended for deterministic unit tests (never call on main thread in UI). */
    fun flushActiveDraftSync(
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        bypassBackoff: Boolean = false
    ): Boolean = ioExecutor.submit<Boolean> {
        flushActiveDraftOnIOQueue(nowSec = nowSec, bypassBackoff = bypassBackoff)
    }.get()

    /** Waits for all queued [ioExecutor] tasks to drain (useful in deterministic tests). */
    fun waitForPendingIO() {
        ioExecutor.submit {}.get()
    }

    /**
     * Core write-order iron law:
     * 1) Respect failure backoff cooldown unless bypassed; if cache invalidated after prior partial write,
     *    rescan `track.jsonl`, truncate any corrupted tail to `validByteLength`, and recover true watermark.
     * 2) Append strictly consecutive unflushed points (`seq == watermark + 1 ...`) and `fsync` (`appendAndSync`).
     * 3) ONLY after fsync succeeds, atomically write `meta.json` with updated `checkpointSequence`.
     * 4) Release flushed points from [sessionHub] memory (guarded by `sessionId`).
     */
    private fun flushActiveDraftOnIOQueue(nowSec: Double, bypassBackoff: Boolean = false): Boolean {
        val snapshot = sessionHub.captureActiveDraftSnapshot() ?: return false
        val sid = snapshot.sessionId
        val nextAllowed = draftFlushNextAllowedAtBySessionId[sid]
        if (!bypassBackoff && nextAllowed != null && nowSec < nextAllowed) {
            return false
        }
        val draftDir = draftDirectory(sid)
        val trackFile = draftTrackFile(sid)
        val metaFile = draftMetaFile(sid)

        return try {
            fileSystem.createDirectory(draftsRootDir, fileProtection = true)
            fileSystem.createDirectory(draftDir, fileProtection = true)

            var diskWatermark = diskTrackWatermarkBySessionId[sid] ?: 0
            if (!validatedTrackFileSessionIds.contains(sid) || draftNeedsDiskRescanSessionIds.contains(sid)) {
                diskWatermark = when (val res = parseTrackJSONLOnIOQueue(trackFile, truncateCorruptedTail = true)) {
                    is TripFileReadOutcome.NotFound -> 0
                    is TripFileReadOutcome.Valid -> res.value.maxValidSequence
                    is TripFileReadOutcome.IOFailure -> throw res.error
                    is TripFileReadOutcome.Corrupted ->
                        throw TripPersistenceError.CorruptedFile(trackFile.name, res.reason)
                }
                diskTrackWatermarkBySessionId[sid] = diskWatermark
                validatedTrackFileSessionIds.add(sid)
                draftNeedsDiskRescanSessionIds.remove(sid)
            }

            // Step 1: Append strictly consecutive newer points (`seq == diskWatermark + 1 ...`) and fsync BEFORE meta.json.
            val pointsToAppend = snapshot.unflushedTrackPoints
                .filter { it.seq > diskWatermark }
                .sortedBy { it.seq }

            var newWatermark = diskWatermark
            if (pointsToAppend.isNotEmpty()) {
                val buffer = ByteArrayOutputStream()
                var expectedNext = diskWatermark + 1
                var appendedSeq = diskWatermark
                for (item in pointsToAppend) {
                    if (item.seq < expectedNext) continue
                    if (item.seq != expectedNext) {
                        throw TripPersistenceError.IOFailed("草稿轨迹序号不连续（预期 $expectedNext，实际 ${item.seq}）")
                    }
                    val lineBytes = TripJsonCodec.encodeSequencedTrackPoint(item).toByteArray(Charsets.UTF_8)
                    buffer.write(lineBytes)
                    buffer.write(0x0A) // '\n'
                    appendedSeq = item.seq
                    expectedNext = item.seq + 1
                }
                val bytes = buffer.toByteArray()
                if (bytes.isNotEmpty()) {
                    fileSystem.appendAndSync(bytes, trackFile, fileProtection = true)
                    newWatermark = appendedSeq
                    diskTrackWatermarkBySessionId[sid] = newWatermark
                }
            }

            // Step 2: ONLY after track.jsonl append+fsync succeeded, atomically write meta.json.
            val meta = TripDraftMeta(
                sessionId = sid,
                startedAt = snapshot.startedAt,
                lastActiveWallTimestamp = snapshot.lastActiveWallTimestamp,
                accumulatedActiveDurationSec = snapshot.accumulatedActiveDurationSec,
                distanceKm = snapshot.distanceKm,
                consumedWh = snapshot.consumedWh,
                regenWh = snapshot.regenWh,
                maxSpeedKmh = snapshot.maxSpeedKmh,
                peakPowerWatts = snapshot.peakPowerWatts,
                peakRegenWatts = snapshot.peakRegenWatts,
                peakDischargeCurrentA = snapshot.peakDischargeCurrentA,
                peakChargeCurrentA = snapshot.peakChargeCurrentA,
                maxCellDeltaMv = snapshot.maxCellDeltaMv,
                maxCellTempC = snapshot.maxCellTempC,
                maxMosTempC = snapshot.maxMosTempC,
                vehicleOdometerCheckDeltaKm = snapshot.vehicleOdometerCheckDeltaKm,
                deviceId = snapshot.deviceId,
                vehicleKey = snapshot.vehicleKey,
                checkpointSequence = newWatermark
            )
            val metaBytes = TripJsonCodec.encodeTripDraftMeta(meta).toByteArray(Charsets.UTF_8)
            fileSystem.writeAtomic(metaBytes, metaFile, fileProtection = true)

            lastFlushBySessionId[sid] = nowSec
            val hadPriorFailure = (draftFlushFailureCountBySessionId.remove(sid) != null)
            draftFlushNextAllowedAtBySessionId.remove(sid)
            if (hadPriorFailure && pendingRetryRecordsBySessionId.isEmpty()) {
                lastErrorMessage = null
                emitStateOnIOQueue()
            }

            // Step 3: Release persisted points from hub memory (safe if session already switched).
            if (newWatermark > 0) {
                sessionHub.markTrackPointsFlushed(targetSessionId = sid, upToSequence = newWatermark)
            }
            true
        } catch (t: Throwable) {
            validatedTrackFileSessionIds.remove(sid)
            draftNeedsDiskRescanSessionIds.add(sid)

            val persistenceError = TripPersistenceError.classify(t)
            val failureCount = (draftFlushFailureCountBySessionId[sid] ?: 0) + 1
            draftFlushFailureCountBySessionId[sid] = failureCount
            val backoffs = config.draftFlushFailureBackoffSec
            if (backoffs.isNotEmpty()) {
                val idx = min(failureCount - 1, backoffs.size - 1)
                val delaySec = max(0.0, backoffs[idx])
                draftFlushNextAllowedAtBySessionId[sid] = nowSec + delaySec
            }
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.warn(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.TRIP_IO,
                event = "draft_flush_failed",
                message = "骑行草稿刷盘失败",
                sessionId = sid,
                kv = mapOf(
                    "failCount" to failureCount.toString(),
                    "error" to persistenceError.userFacingMessage
                )
            )
            lastErrorMessage = persistenceError.userFacingMessage
            emitStateOnIOQueue()
            false
        }
    }

    // MARK: - Archive Execution (Merge + Formal Save + Retry)

    /**
     * Atomically freezes & detaches the active session from [sessionHub] and enqueues background archiving.
     * Safe to call from main thread or any thread. Strictly idempotent per `sessionId`.
     */
    fun archiveActiveSessionAsync(
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        reason: String = "manual",
        bypassMinimumDistance: Boolean = false,
        completion: ((Result<RecordedTrip?>) -> Unit)? = null
    ) {
        val packet = sessionHub.freezeAndDetachActiveSessionForArchive(
            atTimestampSec = atTimestampSec,
            reason = reason,
            bypassMinimumDistance = bypassMinimumDistance
        )
        if (packet == null) {
            completion?.invoke(Result.success(null))
            return
        }
        archiveFrozenPacketAsync(packet) { result ->
            completion?.invoke(result)
        }
    }

    /**
     * Archives an already-frozen [FrozenTripArchivePacket] asynchronously on [ioExecutor].
     * Merges any persisted `track.jsonl` points with `packet.tailTrackPoints` (>20,000 points supported),
     * saves atomically via [TripRecorderStore], and schedules automatic backoff retries on failure.
     */
    fun archiveFrozenPacketAsync(
        packet: FrozenTripArchivePacket,
        completion: ((Result<RecordedTrip>) -> Unit)? = null
    ) {
        ioExecutor.execute {
            val result = archiveFrozenPacketOnIOQueue(packet)
            completion?.invoke(result)
        }
    }

    fun archiveFrozenPacketSync(packet: FrozenTripArchivePacket): Result<RecordedTrip> =
        ioExecutor.submit<Result<RecordedTrip>> {
            archiveFrozenPacketOnIOQueue(packet)
        }.get()

    private fun archiveFrozenPacketOnIOQueue(
        packet: FrozenTripArchivePacket,
        initialAttempt: Boolean = true
    ): Result<RecordedTrip> {
        val sid = packet.sessionId

        when (val tomb = readLocalDeletionMarkerOnIOQueue(sid)) {
            is LocalDeletionMarkerReadOutcome.Loaded ->
                return Result.failure(TripPersistenceError.IOFailed("该行程已被用户删除，禁止重新恢复"))
            is LocalDeletionMarkerReadOutcome.IOFailure -> {
                lastErrorMessage = "无法确认删除标记状态，已暂停归档以防止误恢复已删除行程：${deletionErrorDetail(tomb.error)}"
                emitStateOnIOQueue()
                return Result.failure(tomb.error)
            }
            LocalDeletionMarkerReadOutcome.NotFound -> Unit
        }

        // Strict disk-backed idempotency by full `summary.id == packet.sessionId`.
        when (val existingOutcome = recorderStore.findValidFormalTrip(sid)) {
            is TripFileReadOutcome.Valid -> {
                archivedSuccessSessionIds.add(sid)
                activeRetryFutures.remove(sid)?.cancel(false)
                pendingRetryRecordsBySessionId.remove(sid)
                recoverableDraftsBySessionId.remove(sid)
                cleanupSessionArtifactsOnIOQueue(sid)
                if (pendingRetryRecordsBySessionId.isEmpty()) {
                    lastErrorMessage = null
                }
                emitStateOnIOQueue()
                return Result.success(existingOutcome.value)
            }
            is TripFileReadOutcome.IOFailure -> {
                return recordArchiveFailureOnIOQueue(
                    sessionId = sid,
                    tripForDisplay = RecordedTrip(summary = packet.summary, trackPoints = emptyList()),
                    frozenPacket = packet,
                    error = existingOutcome.error,
                    initialAttempt = initialAttempt
                )
            }
            is TripFileReadOutcome.NotFound, is TripFileReadOutcome.Corrupted -> Unit
        }

        val mergedResult = mergePersistedAndTailTrackPointsOnIOQueue(packet)
        val mergedPoints = mergedResult.getOrElse { err ->
            val pErr = TripPersistenceError.classify(err)
            return recordArchiveFailureOnIOQueue(
                sessionId = sid,
                tripForDisplay = RecordedTrip(summary = packet.summary, trackPoints = emptyList()),
                frozenPacket = packet,
                error = pErr,
                initialAttempt = initialAttempt
            )
        }
        val fullTrip = RecordedTrip(summary = packet.summary, trackPoints = mergedPoints)
        return saveTripWithRetryOnIOQueue(fullTrip, frozenPacket = null, initialAttempt = initialAttempt)
    }

    private fun mergePersistedAndTailTrackPointsOnIOQueue(
        packet: FrozenTripArchivePacket
    ): Result<List<TripTrackPoint>> {
        val sid = packet.sessionId
        val trackFile = draftTrackFile(sid)
        val tailPoints = packet.tailTrackPoints
        val maxTailSeq = tailPoints.maxOfOrNull { it.seq } ?: 0
        val expectedTotal = max(packet.totalTrackPointCount, max(packet.lastFlushedSequence, maxTailSeq))

        val bySeq = HashMap<Int, TripTrackPoint>(expectedTotal + 8)
        when (val parseOutcome = parseTrackJSONLOnIOQueue(trackFile, truncateCorruptedTail = false)) {
            is TripFileReadOutcome.IOFailure -> return Result.failure(parseOutcome.error)
            is TripFileReadOutcome.NotFound -> {
                if (packet.lastFlushedSequence > 0) {
                    return Result.failure(
                        TripPersistenceError.IOFailed(
                            "草稿轨迹文件缺失（预期已刷盘 ${packet.lastFlushedSequence} 个轨迹点），已保留现场供重试"
                        )
                    )
                }
            }
            is TripFileReadOutcome.Corrupted -> {
                if (packet.lastFlushedSequence > 0) {
                    return Result.failure(TripPersistenceError.CorruptedFile(trackFile.name, parseOutcome.reason))
                }
            }
            is TripFileReadOutcome.Valid -> {
                val parsed = parseOutcome.value
                if (packet.lastFlushedSequence > 0 && parsed.maxValidSequence < packet.lastFlushedSequence) {
                    return Result.failure(
                        TripPersistenceError.IOFailed(
                            "草稿轨迹不完整（磁盘仅 ${parsed.maxValidSequence} 点，预期至少 ${packet.lastFlushedSequence} 点）"
                        )
                    )
                }
                for (item in parsed.points) {
                    bySeq[item.seq] = item.point
                }
            }
        }

        for (item in tailPoints) {
            if (!bySeq.containsKey(item.seq)) {
                bySeq[item.seq] = item.point
            }
        }

        if (expectedTotal == 0) {
            return Result.success(emptyList())
        }

        val merged = ArrayList<TripTrackPoint>(expectedTotal)
        for (seq in 1..expectedTotal) {
            val pt = bySeq[seq] ?: return Result.failure(
                TripPersistenceError.IOFailed(
                    "合并轨迹序号存在缺口（缺失序号 #$seq，共预期 $expectedTotal 点），已保留草稿供重试"
                )
            )
            merged.add(pt)
        }
        if (bySeq.size != expectedTotal) {
            return Result.failure(
                TripPersistenceError.IOFailed("合并轨迹点数不一致（实际 ${bySeq.size} 点，预期 $expectedTotal 点）")
            )
        }
        return Result.success(merged)
    }

    private fun saveTripWithRetryOnIOQueue(
        trip: RecordedTrip,
        frozenPacket: FrozenTripArchivePacket? = null,
        initialAttempt: Boolean
    ): Result<RecordedTrip> {
        val sid = trip.id

        // Final anti-resurrection guard: NEVER write or revive a trip whose deletion tombstone exists on disk,
        // even if startup scanning of the Deleted directory encountered EIO.
        when (val tomb = readLocalDeletionMarkerOnIOQueue(sid)) {
            is LocalDeletionMarkerReadOutcome.Loaded -> {
                activeRetryFutures.remove(sid)?.cancel(false)
                pendingRetryRecordsBySessionId.remove(sid)
                recoverableDraftsBySessionId.remove(sid)
                val err = TripPersistenceError.IOFailed("该行程已被用户删除，禁止重新写入正式文件")
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(err)
            }
            is LocalDeletionMarkerReadOutcome.IOFailure -> {
                lastErrorMessage = "无法确认删除标记状态，已暂停写入以防止误恢复已删除行程：${deletionErrorDetail(tomb.error)}"
                emitStateOnIOQueue()
                return Result.failure(tomb.error)
            }
            LocalDeletionMarkerReadOutcome.NotFound -> Unit
        }

        // Always re-check higher-priority formal trip before final write.
        when (val existingOutcome = recorderStore.findValidFormalTrip(sid)) {
            is TripFileReadOutcome.Valid -> {
                archivedSuccessSessionIds.add(sid)
                uncertainHighPrioritySessionIds.remove(sid)
                activeRetryFutures.remove(sid)?.cancel(false)
                pendingRetryRecordsBySessionId.remove(sid)
                recoverableDraftsBySessionId.remove(sid)
                cleanupSessionArtifactsOnIOQueue(sid)
                if (pendingRetryRecordsBySessionId.isEmpty()) {
                    lastErrorMessage = null
                }
                emitStateOnIOQueue()
                return Result.success(existingOutcome.value)
            }
            is TripFileReadOutcome.IOFailure -> {
                uncertainHighPrioritySessionIds.add(sid)
                return recordArchiveFailureOnIOQueue(
                    sessionId = sid,
                    tripForDisplay = trip,
                    frozenPacket = frozenPacket,
                    error = existingOutcome.error,
                    initialAttempt = initialAttempt
                )
            }
            is TripFileReadOutcome.NotFound, is TripFileReadOutcome.Corrupted -> Unit
        }

        return try {
            recorderStore.save(trip, bypassMinimumDistance = true)
            archivedSuccessSessionIds.add(sid)
            uncertainHighPrioritySessionIds.remove(sid)
            activeRetryFutures.remove(sid)?.cancel(false)
            pendingRetryRecordsBySessionId.remove(sid)
            recoverableDraftsBySessionId.remove(sid)
            cleanupSessionArtifactsOnIOQueue(sid)
            if (pendingRetryRecordsBySessionId.isEmpty()) {
                lastErrorMessage = null
            }
            emitTripSavedOnIOQueue(trip)
            emitStateOnIOQueue()
            Result.success(trip)
        } catch (t: Throwable) {
            val persistenceError = TripPersistenceError.classify(t)
            recordArchiveFailureOnIOQueue(
                sessionId = sid,
                tripForDisplay = trip,
                frozenPacket = frozenPacket,
                error = persistenceError,
                initialAttempt = initialAttempt
            )
        }
    }

    private fun recordArchiveFailureOnIOQueue(
        sessionId: String,
        tripForDisplay: RecordedTrip,
        frozenPacket: FrozenTripArchivePacket?,
        error: TripPersistenceError,
        initialAttempt: Boolean
    ): Result<RecordedTrip> {
        val now = System.currentTimeMillis() / 1000.0
        val existing = pendingRetryRecordsBySessionId[sessionId]
        val baseRetryCount = existing?.retryCount ?: 0
        val record = PendingRetryTripRecord(
            trip = if (existing?.frozenPacket == null && frozenPacket == null) tripForDisplay else (existing?.trip ?: tripForDisplay),
            frozenPacket = frozenPacket ?: existing?.frozenPacket,
            retryCount = if (initialAttempt) baseRetryCount else baseRetryCount + 1,
            lastErrorMessage = error.userFacingMessage,
            createdAt = existing?.createdAt ?: now,
            lastAttemptAt = now
        )
        pendingRetryRecordsBySessionId[sessionId] = record
        lastErrorMessage = error.userFacingMessage
        com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.error(
            module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.TRIP_IO,
            event = "archive_save_failed",
            message = "骑行归档保存失败，已加入重试队列",
            sessionId = sessionId,
            kv = mapOf(
                "retryCount" to record.retryCount.toString(),
                "error" to error.userFacingMessage
            )
        )

        persistPendingRetryRecordBestEffortOnIOQueue(record)

        if (record.retryCount < config.effectiveMaxAutoRetries) {
            scheduleAutoRetryOnIOQueue(sessionId = sessionId, attemptIndex = record.retryCount)
        }
        emitStateOnIOQueue()
        return Result.failure(error)
    }

    private fun scheduleAutoRetryOnIOQueue(sessionId: String, attemptIndex: Int) {
        activeRetryFutures.remove(sessionId)?.cancel(false)
        val intervals = config.retryBackoffIntervalsSec
        val delaySec = if (intervals.isEmpty()) {
            2.0
        } else {
            val clampedIndex = min(max(0, attemptIndex), intervals.size - 1)
            max(0.005, intervals[clampedIndex])
        }
        val delayMs = max(5L, (delaySec * 1000.0).roundToLong())
        val future = ioExecutor.schedule(
            {
                activeRetryFutures.remove(sessionId)
                val record = pendingRetryRecordsBySessionId[sessionId] ?: return@schedule
                val fp = record.frozenPacket
                if (fp != null) {
                    archiveFrozenPacketOnIOQueue(fp, initialAttempt = false)
                } else {
                    saveTripWithRetryOnIOQueue(record.trip, frozenPacket = null, initialAttempt = false)
                }
            },
            delayMs,
            TimeUnit.MILLISECONDS
        )
        activeRetryFutures[sessionId] = future
    }

    private fun persistPendingRetryRecordBestEffortOnIOQueue(record: PendingRetryTripRecord) {
        runCatching {
            fileSystem.createDirectory(pendingRetriesRootDir, fileProtection = true)
            val bytes = TripJsonCodec.encodePendingRetryRecord(record).toByteArray(Charsets.UTF_8)
            fileSystem.writeAtomic(bytes, pendingRetryFile(record.id), fileProtection = true)
        }
    }

    private fun readPendingRetryRecordOnIOQueue(sessionId: String): TripFileReadOutcome<PendingRetryTripRecord> {
        pendingRetryRecordsBySessionId[sessionId]?.let { return TripFileReadOutcome.Valid(it) }
        val file = pendingRetryFile(sessionId)
        val data = try {
            fileSystem.readData(file)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) return TripFileReadOutcome.NotFound
            return TripFileReadOutcome.IOFailure(TripPersistenceError.classify(t))
        }
        val raw = runCatching { String(data, Charsets.UTF_8) }.getOrNull()
            ?: return TripFileReadOutcome.Corrupted("待重试副本编码损坏")
        val record = TripJsonCodec.decodePendingRetryRecord(raw)
        if (record != null &&
            record.id == sessionId &&
            ((record.frozenPacket?.let { it.sessionId == sessionId && TripRecorderStore.isValidSummary(it.summary) } == true) ||
                TripRecorderStore.isValidRecordedTrip(record.trip, expectedSessionId = sessionId))
        ) {
            return TripFileReadOutcome.Valid(record)
        }
        val rawTrip = TripRecorderStore.decodeValidTrip(data, expectedSessionId = sessionId)
        if (rawTrip != null) {
            return TripFileReadOutcome.Valid(
                PendingRetryTripRecord(
                    trip = rawTrip,
                    retryCount = 0,
                    lastErrorMessage = "待重试保存的行程"
                )
            )
        }
        return TripFileReadOutcome.Corrupted("待重试副本 JSON 损坏或 sessionId 不匹配")
    }

    private fun cleanupDraftOnlyOnIOQueue(sessionId: String) {
        clearDraftMemoryCachesOnIOQueue(sessionId)
        runCatching { fileSystem.removeItem(draftDirectory(sessionId)) }
    }

    private fun cleanupPendingRetryOnlyOnIOQueue(sessionId: String) {
        runCatching { fileSystem.removeItem(pendingRetryFile(sessionId)) }
    }

    private fun cleanupSessionArtifactsOnIOQueue(sessionId: String) {
        uncertainHighPrioritySessionIds.remove(sessionId)
        cleanupPendingRetryOnlyOnIOQueue(sessionId)
        cleanupDraftOnlyOnIOQueue(sessionId)
    }

    // MARK: - Deletion Tombstone & Unified Formal Trip Deletion

    private fun readLocalDeletionMarkerOnIOQueue(sessionId: String): LocalDeletionMarkerReadOutcome =
        TripFolderSyncEngine.readLocalDeletionMarkerOutcome(
            sessionId = sessionId,
            baseDir = recorderStore.storageDir,
            fileSystem = fileSystem
        )

    private fun hasValidDeletionTombstoneOnIOQueue(sessionId: String): Boolean =
        readLocalDeletionMarkerOnIOQueue(sessionId) is LocalDeletionMarkerReadOutcome.Loaded

    /**
     * R6-01: Marker read I/O errors (e.g. EIO) MUST be treated as uncertain/evidence-retained,
     * never as "marker does not exist".
     */
    private fun deletionMarkerPreservedOnIOQueue(sessionId: String, step2Succeeded: Boolean): Boolean =
        when (readLocalDeletionMarkerOnIOQueue(sessionId)) {
            is LocalDeletionMarkerReadOutcome.Loaded,
            is LocalDeletionMarkerReadOutcome.IOFailure -> true
            is LocalDeletionMarkerReadOutcome.NotFound -> step2Succeeded
        }

    private fun escapeTombstoneJsonString(raw: String): String =
        raw.replace("\\", "\\\\").replace("\"", "\\\"")

    private fun writeDeletionTombstoneOnIOQueue(
        sessionId: String,
        scopeId: String? = null,
        transactionId: String? = null,
        stage: String? = LocalDeletionMarkerRecord.VALID_LOCAL_DELETE_INTENT_STAGE
    ): TripPersistenceError? {
        return try {
            fileSystem.createDirectory(deletedMarkersRootDir, fileProtection = true)
            val nowSec = System.currentTimeMillis() / 1000.0
            val sb = StringBuilder(160)
            sb.append("{\"sessionId\":\"").append(escapeTombstoneJsonString(sessionId)).append('"')
            sb.append(",\"deletedAt\":").append(nowSec)
            val trimmedScope = scopeId?.trim()?.takeIf { it.isNotEmpty() }
            val trimmedTx = transactionId?.trim()?.takeIf { it.isNotEmpty() }
            val trimmedStage = stage?.trim()?.takeIf { it.isNotEmpty() }
            if (trimmedScope != null) {
                sb.append(",\"scopeId\":\"").append(escapeTombstoneJsonString(trimmedScope)).append('"')
            }
            if (trimmedTx != null) {
                sb.append(",\"transactionId\":\"").append(escapeTombstoneJsonString(trimmedTx)).append('"')
            }
            if (trimmedStage != null) {
                sb.append(",\"stage\":\"").append(escapeTombstoneJsonString(trimmedStage)).append('"')
            }
            sb.append('}')
            val payload = sb.toString().toByteArray(Charsets.UTF_8)
            fileSystem.writeAtomic(payload, deletedMarkerFile(sessionId), fileProtection = true)
            null
        } catch (t: Throwable) {
            TripPersistenceError.classify(t)
        }
    }

    private fun removeDeletionTombstoneOnIOQueue(sessionId: String) {
        runCatching { fileSystem.removeItem(deletedMarkerFile(sessionId)) }
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        if (safeId != sessionId) {
            runCatching {
                fileSystem.removeItem(File(deletedMarkersRootDir, "$safeId.${TripFolderSyncEngine.TOMBSTONE_EXT}"))
            }
        }
    }

    private fun clearDraftMemoryCachesOnIOQueue(sessionId: String) {
        lastFlushBySessionId.remove(sessionId)
        diskTrackWatermarkBySessionId.remove(sessionId)
        validatedTrackFileSessionIds.remove(sessionId)
        draftNeedsDiskRescanSessionIds.remove(sessionId)
        draftFlushFailureCountBySessionId.remove(sessionId)
        draftFlushNextAllowedAtBySessionId.remove(sessionId)
    }

    private fun tryRemoveAuxiliaryArtifactsStrictOnIOQueue(sessionId: String): TripPersistenceError? {
        var firstError: TripPersistenceError? = null

        try {
            fileSystem.removeItem(pendingRetryFile(sessionId))
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                firstError = firstError ?: TripPersistenceError.classify(t)
            }
        }

        try {
            fileSystem.removeItem(draftDirectory(sessionId))
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                firstError = firstError ?: TripPersistenceError.classify(t)
            }
        }

        return firstError
    }

    /**
     * Unified deletion entry point for a formal trip by [sessionId].
     * Coordinates Tombstone-first transaction, formal file deletion, memory retry cancellation,
     * and strict auxiliary artifact cleanup (`PendingRetries` + `Drafts`).
     */
    fun deleteFormalTripAsync(
        sessionId: String,
        completion: ((Result<TripDeletionOutcome>) -> Unit)? = null
    ) {
        ioExecutor.execute {
            val result = deleteFormalTripOnIOQueue(sessionId)
            completion?.invoke(result)
        }
    }

    fun deleteFormalTripSync(sessionId: String): Result<TripDeletionOutcome> =
        ioExecutor.submit<Result<TripDeletionOutcome>> {
            deleteFormalTripOnIOQueue(sessionId)
        }.get()

    private fun deleteFormalTripOnIOQueue(sessionId: String): Result<TripDeletionOutcome> {
        // Step 1: Non-destructive pre-check on formal trip readability before persisting tombstone or deleting data.
        val formalCheck = recorderStore.findValidFormalTrip(sessionId)
        if (formalCheck is TripFileReadOutcome.IOFailure) {
            lastErrorMessage = "删除未提交（无法读取原始行程，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(formalCheck.error)}"
            emitStateOnIOQueue()
            return Result.failure(formalCheck.error)
        }

        // Step 1.2 (R6-02a / R6-02b): Inspect existing local deletion marker before starting a new
        // cloud transaction so an unfinished attributed deletion (same scope or prior unbound/switched scope)
        // is never overwritten or lost. Read I/O errors fail-closed.
        val existingAttributedMarker: LocalDeletionMarkerRecord? = when (val markerRead = readLocalDeletionMarkerOnIOQueue(sessionId)) {
            is LocalDeletionMarkerReadOutcome.IOFailure -> {
                lastErrorMessage = "删除未提交（无法读取现有删除标记，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(markerRead.error)}"
                emitStateOnIOQueue()
                return Result.failure(markerRead.error)
            }
            is LocalDeletionMarkerReadOutcome.Loaded ->
                if (markerRead.marker.hasAttributedTransaction) markerRead.marker else null
            is LocalDeletionMarkerReadOutcome.NotFound -> null
        }

        // Step 1.5 (R2-03, R3-01, R7-01): Freeze (scopeId, bindingEpoch, transactionId) ONCE and classify
        // cross-scope vs same-scope retry BEFORE calling `prepare`:
        // - Cross-scope retry (`preserveCrossScopeMarker == true`): NEVER prepare/commit/rollback on the
        //   newly bound folder B (`txContext = null`), preventing Folder B outbox contamination.
        // - Same-scope retry (`reuseSameScope == true`): reuse the original attributed `transactionId`
        //   across `prepare`, `commit`, `rollback`, and `releaseActive`.
        val cloudHooks = synchronized(callbackLock) { _cloudDeletionHooks }
        val rawTxContext = cloudHooks?.begin?.invoke(sessionId)
        val preserveCrossScopeMarker = (existingAttributedMarker != null && existingAttributedMarker.scopeId != rawTxContext?.scopeId)
        val reuseSameScope = (!preserveCrossScopeMarker && existingAttributedMarker != null && existingAttributedMarker.scopeId == rawTxContext?.scopeId)
        val txContext: TripDeleteTransactionContext? = when {
            preserveCrossScopeMarker -> null
            reuseSameScope && rawTxContext != null && !existingAttributedMarker?.transactionId.isNullOrBlank() ->
                rawTxContext.copy(transactionId = existingAttributedMarker!!.transactionId!!)
            else -> rawTxContext
        }
        if (cloudHooks != null && txContext != null) {
            try {
                cloudHooks.prepare(txContext)
            } catch (t: Throwable) {
                val err = TripPersistenceError.classify(t)
                lastErrorMessage = "删除未提交（云同步删除事务准备失败，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(err)}"
                emitStateOnIOQueue()
                return Result.failure(err)
            }
        }

        // Step 2: Atomically persist local crash-safe deletion tombstone FIRST before ANY destructive deletion.
        // R6-02b / R7-01: If an unfinished attributed marker belongs to a DIFFERENT scope (e.g. folder unbound or switched),
        // preserve it untouched so the original scope's PREPARING transaction is never orphaned.
        val localMarkerCommittedForCurrentTx: Boolean
        if (preserveCrossScopeMarker) {
            localMarkerCommittedForCurrentTx = false
        } else {
            val tombstoneError = writeDeletionTombstoneOnIOQueue(
                sessionId = sessionId,
                scopeId = txContext?.scopeId,
                transactionId = txContext?.transactionId,
                stage = "local_delete_intent"
            )
            if (tombstoneError != null) {
                if (cloudHooks != null && txContext != null) {
                    if (reuseSameScope) {
                        runCatching { cloudHooks.releaseActive?.invoke(txContext) }
                    } else {
                        runCatching { cloudHooks.rollback(txContext) }
                            .onFailure { runCatching { cloudHooks.releaseActive?.invoke(txContext) } }
                    }
                }
                lastErrorMessage = "删除未提交（删除标记写入失败，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(tombstoneError)}"
                emitStateOnIOQueue()
                return Result.failure(tombstoneError)
            }
            localMarkerCommittedForCurrentTx = true
        }

        // Step 3: Delete formal trip file(s). Once Step 2 succeeds for the current transaction (R4-02 & R6-01),
        // NEVER roll back .preparing (even if re-reading the marker hits EIO); only release the in-process
        // active lease so crash recovery reconciles to COMMITTED.
        try {
            recorderStore.delete(sessionId, notifySyncHooks = (cloudHooks == null && !preserveCrossScopeMarker))
        } catch (t: Throwable) {
            val err = TripPersistenceError.classify(t)
            if (cloudHooks != null && txContext != null) {
                if (localMarkerCommittedForCurrentTx) {
                    runCatching { cloudHooks.releaseActive?.invoke(txContext) }
                } else {
                    runCatching { cloudHooks.rollback(txContext) }
                        .onFailure { runCatching { cloudHooks.releaseActive?.invoke(txContext) } }
                }
            }
            val tombstonePersisted = localMarkerCommittedForCurrentTx ||
                preserveCrossScopeMarker ||
                deletionMarkerPreservedOnIOQueue(sessionId, step2Succeeded = localMarkerCommittedForCurrentTx)
            lastErrorMessage = if (tombstonePersisted) {
                "删除行程文件失败（已记录防恢复删除标记，后续重启或重试将继续补清）：${deletionErrorDetail(err)}"
            } else {
                "删除未提交（删除标记未落盘，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(err)}"
            }
            emitStateOnIOQueue()
            return Result.failure(err)
        }

        // Step 3.5: Local deletion succeeded -> commit cloud deletion transaction (R5-01 + R8-P1-02: capture error, release own lease, retain marker).
        var cloudCommitError: TripPersistenceError? = null
        if (cloudHooks != null && txContext != null) {
            try {
                cloudHooks.commit(txContext)
            } catch (t: Throwable) {
                cloudCommitError = TripPersistenceError.classify(t)
                runCatching { cloudHooks.releaseActive?.invoke(txContext) }
            }
        }

        // Step 3.6 (R6-02b): If a prior scope's attributed marker was preserved across unbind or folder switch,
        // promote that original scope's matching PREPARING record to COMMITTED before removing the marker.
        if (preserveCrossScopeMarker) {
            val origScope = existingAttributedMarker?.scopeId
            val origTx = existingAttributedMarker?.transactionId
            if (!origScope.isNullOrBlank() && !origTx.isNullOrBlank()) {
                try {
                    TripSyncOutboxStore(recorderStore.storageDir, fileSystem).promotePreparedDeletionIfMatching(
                        sessionId = sessionId,
                        scopeId = origScope,
                        transactionId = origTx
                    )
                } catch (t: Throwable) {
                    if (cloudCommitError == null) {cloudCommitError = TripPersistenceError.classify(t)}
                }
            }
        }

        // Step 4: Cancel in-memory retry timers & purge in-memory state for this sessionId.
        activeRetryFutures.remove(sessionId)?.cancel(false)
        pendingRetryRecordsBySessionId.remove(sessionId)
        recoverableDraftsBySessionId.remove(sessionId)
        archivedSuccessSessionIds.remove(sessionId)
        uncertainHighPrioritySessionIds.remove(sessionId)
        clearDraftMemoryCachesOnIOQueue(sessionId)

        // Step 5: Strictly clean auxiliary files (PendingRetries + Drafts); retain Deleted/<id>.deleted on any failure.
        val auxError = tryRemoveAuxiliaryArtifactsStrictOnIOQueue(sessionId)
        if (auxError != null || cloudCommitError != null) {
            val tombstonePersisted = deletionMarkerPreservedOnIOQueue(
                sessionId,
                step2Succeeded = localMarkerCommittedForCurrentTx || preserveCrossScopeMarker
            )
            val primaryError = auxError ?: cloudCommitError!!
            lastErrorMessage = when {
                auxError != null && tombstonePersisted ->
                    "行程已删除，但辅助缓存清理失败（已记录防恢复删除标记，后续重启或重试将继续补清）：${deletionErrorDetail(auxError)}"
                auxError != null ->
                    "删除未完全提交（删除标记未落盘，辅助缓存清理失败，请排查磁盘空间或权限后重试）：${deletionErrorDetail(auxError)}"
                tombstonePersisted ->
                    "行程已在本地删除，但云同步删除事务提交失败（已保留删除标记，后续重启或同步将继续补提）：${deletionErrorDetail(primaryError)}"
                else ->
                    "行程已在本地删除，但云同步删除事务提交失败且删除标记未落盘，请检查存储后重试：${deletionErrorDetail(primaryError)}"
            }
            emitStateOnIOQueue()
            return Result.success(
                TripDeletionOutcome(
                    sessionId = sessionId,
                    auxiliaryCleanupError = primaryError,
                    tombstonePersisted = tombstonePersisted
                )
            )
        }

        // Step 6: Both formal file and all auxiliary artifacts confirmed absent -> safe to remove deletion tombstone.
        removeDeletionTombstoneOnIOQueue(sessionId)
        if (pendingRetryRecordsBySessionId.isEmpty()) {
            lastErrorMessage = null
        }
        emitStateOnIOQueue()
        return Result.success(
            TripDeletionOutcome(
                sessionId = sessionId,
                auxiliaryCleanupError = null,
                tombstonePersisted = false
            )
        )
    }

    // MARK: - Unified Startup Recovery Arbitration

    fun performStartupRecoveryAsync(
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        completion: ((TripRecoveryReport) -> Unit)? = null
    ) {
        ioExecutor.execute {
            val report = performStartupRecoveryOnIOQueue(nowSec)
            completion?.invoke(report)
        }
    }

    fun performStartupRecoverySync(nowSec: Double = System.currentTimeMillis() / 1000.0): TripRecoveryReport =
        ioExecutor.submit<TripRecoveryReport> {
            performStartupRecoveryOnIOQueue(nowSec)
        }.get()

    private fun performStartupRecoveryOnIOQueue(nowSec: Double): TripRecoveryReport {
        val autoRecoveredIds = mutableListOf<String>()
        val cleanedRedundantIds = mutableListOf<String>()
        val newQuarantined = mutableListOf<QuarantinedTripArtifact>()
        val recoveryErrors = mutableListOf<String>()
        var recoveryIOErrorMessage: String? = null

        runCatching { fileSystem.createDirectory(recorderStore.storageDir, fileProtection = true) }
        runCatching { fileSystem.createDirectory(draftsRootDir, fileProtection = true) }
        runCatching { fileSystem.createDirectory(pendingRetriesRootDir, fileProtection = true) }

        // 0. Process persistent deletion tombstones first with strict schema/UTF-8 validation (R5-01, R5-02).
        // If Deleted directory itself cannot be read (EIO/EACCES), halt startup auto-recovery and destructive cleanup!
        val deletedSessionIds = HashSet<String>()
        val failedMarkerSessionIds = HashSet<String>()
        val outboxForPromotion = TripSyncOutboxStore(recorderStore.storageDir, fileSystem)

        val markerScan = TripFolderSyncEngine.scanLocalDeletionMarkersOutcome(recorderStore.storageDir, fileSystem)
        when (markerScan) {
            is LocalDeletionMarkerScanOutcome.DirectoryFailure -> {
                val msg = "无法读取删除标记目录，已暂停启动自动恢复与清理以防止误恢复已删除行程：${deletionErrorDetail(markerScan.error)}"
                recoveryErrors.add(msg)
                lastErrorMessage = msg
                emitStateOnIOQueue()
                return TripRecoveryReport(
                    autoRecoveredTripIds = emptyList(),
                    cleanedRedundantSessionIds = emptyList(),
                    recoverableDrafts = recoverableDraftsBySessionId.values.sortedByDescending { it.startedAt },
                    pendingFailedTrips = pendingRetryRecordsBySessionId.values.sortedByDescending { it.createdAt },
                    quarantinedArtifacts = emptyList(),
                    errors = recoveryErrors,
                    validFormalTripIds = emptySet(),
                    uncertainSessionIds = uncertainHighPrioritySessionIds.toSet(),
                    hasGlobalUncertainty = true
                )
            }
            is LocalDeletionMarkerScanOutcome.Scanned -> {
                for (failure in markerScan.failures) {
                    failedMarkerSessionIds.add(failure.fileStem)
                    uncertainHighPrioritySessionIds.add(failure.fileStem)
                    val msg = "删除标记文件异常（${failure.fileName}），已保留现场并暂停该行程恢复：${deletionErrorDetail(failure.error)}"
                    recoveryErrors.add(msg)
                    if (recoveryIOErrorMessage == null) {
                        recoveryIOErrorMessage = msg
                    }
                }
                for (marker in markerScan.validMarkers) {
                    val deletedSid = marker.sessionId
                    if (failedMarkerSessionIds.contains(deletedSid)) continue
                    deletedSessionIds.add(deletedSid)

                    activeRetryFutures.remove(deletedSid)?.cancel(false)
                    pendingRetryRecordsBySessionId.remove(deletedSid)
                    recoverableDraftsBySessionId.remove(deletedSid)
                    archivedSuccessSessionIds.remove(deletedSid)
                    uncertainHighPrioritySessionIds.remove(deletedSid)
                    clearDraftMemoryCachesOnIOQueue(deletedSid)

                    var formalDeleteError: TripPersistenceError? = null
                    try {
                        // R3-02: Local crash-recovery Deleted/ cleanup MUST NOT notify cloud sync hooks (prevents Folder B pollution).
                        recorderStore.delete(deletedSid, notifySyncHooks = false)
                    } catch (t: Throwable) {
                        formalDeleteError = TripPersistenceError.classify(t)
                    }

                    val auxErr = tryRemoveAuxiliaryArtifactsStrictOnIOQueue(deletedSid)

                    // R5-01: Promote matching PREPARING outbox entry to COMMITTED BEFORE removing Deleted/<id>.deleted.
                    var outboxPromoteError: TripPersistenceError? = null
                    if (formalDeleteError == null && auxErr == null && marker.hasAttributedTransaction) {
                        try {
                            outboxForPromotion.promotePreparedDeletionIfMatching(
                                sessionId = deletedSid,
                                scopeId = marker.scopeId!!,
                                transactionId = marker.transactionId!!,
                                nowSec = nowSec
                            )
                        } catch (t: Throwable) {
                            outboxPromoteError = TripPersistenceError.classify(t)
                        }
                    }

                    // F04: Detach any remaining live manual markers for this discarded session BEFORE removing Deleted/<id>.deleted.
                    var markerDetachError: TripPersistenceError? = null
                    if (formalDeleteError == null && auxErr == null && outboxPromoteError == null) {
                        markerDetachError = detachMarkersIfHookedOnIOQueue(deletedSid)
                    }

                    if (formalDeleteError == null && auxErr == null && outboxPromoteError == null && markerDetachError == null) {
                        removeDeletionTombstoneOnIOQueue(deletedSid)
                        cleanedRedundantIds.add(deletedSid)
                    } else {
                        val cleanupErr = formalDeleteError ?: auxErr ?: outboxPromoteError ?: markerDetachError!!
                        val msg = if (markerDetachError != null && formalDeleteError == null && auxErr == null && outboxPromoteError == null) {
                            "已放弃行程的手动打点解绑未完成（已保留删除标记，故障解除重启后将继续补偿）：${deletionErrorDetail(markerDetachError)}"
                        } else if (outboxPromoteError != null && formalDeleteError == null && auxErr == null) {
                            "已提交删除的云同步事务晋升失败（已保留删除标记，后续重启或同步将继续补提）：${deletionErrorDetail(cleanupErr)}"
                        } else {
                            "已提交删除的行程补清未完成（已记录防恢复删除标记，后续重启或重试将继续补清）：${deletionErrorDetail(cleanupErr)}"
                        }
                        recoveryErrors.add(msg)
                        if (recoveryIOErrorMessage == null) {
                            recoveryIOErrorMessage = msg
                        }
                    }
                }
            }
        }

        // Step 0b: Recover interrupted orphan/short-trip draft discards (`DraftDiscards/<sessionId>.draftdiscard`).
        // Strictly isolated from whole-trip `Deleted/`: NEVER deletes formal trips or PendingRetries,
        // NEVER touches existing whole-trip `Deleted/` markers, and re-arbitrates Priority 1 / Priority 2 before detaching markers.
        var draftDiscardGlobalUncertainty = false
        when (val draftDiscardDirProbe = fileSystem.probeFileExistence(draftDiscardsRootDir)) {
            is FileExistenceOutcome.NotFound -> Unit
            is FileExistenceOutcome.IOFailure -> {
                draftDiscardGlobalUncertainty = true
                val msg = "孤立草稿清理目录读取失败，已保留现场：${deletionErrorDetail(draftDiscardDirProbe.error)}"
                recoveryErrors.add(msg)
                if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
            }
            is FileExistenceOutcome.Exists -> {
                val entriesResult = try {
                    Result.success(fileSystem.contentsOfDirectory(draftDiscardsRootDir))
                } catch (t: Throwable) {
                    Result.failure(TripPersistenceError.classify(t))
                }
                val entries = entriesResult.getOrElse { err ->
                    draftDiscardGlobalUncertainty = true
                    val pErr = err as? TripPersistenceError ?: TripPersistenceError.classify(err)
                    val msg = "孤立草稿清理目录遍历失败，已保留现场：${deletionErrorDetail(pErr)}"
                    recoveryErrors.add(msg)
                    if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                    emptyList()
                }
                for (file in entries.sortedBy { it.name }) {
                    if (!file.name.endsWith(".draftdiscard")) continue
                    val stem = file.name.removeSuffix(".draftdiscard")
                    if (stem.isBlank()) continue
                    val sid = try {
                        val raw = fileSystem.readData(file).toString(Charsets.UTF_8)
                        val obj = TripJsonCodec.parseJsonObject(raw)
                        val parsedSid = obj?.get("sessionId") as? String
                        if (parsedSid.isNullOrBlank()) {
                            throw java.io.IOException("Invalid draftdiscard marker: missing sessionId")
                        }
                        parsedSid
                    } catch (t: Throwable) {
                        uncertainHighPrioritySessionIds.add(stem)
                        val pErr = TripPersistenceError.classify(t)
                        val msg = "孤立草稿清理标记读取异常（${file.name}），已保留现场：${deletionErrorDetail(pErr)}"
                        recoveryErrors.add(msg)
                        if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                        continue
                    }

                    // If whole-trip Deleted/ owns this sessionId, never interfere with whole-trip marker or logic.
                    if (deletedSessionIds.contains(sid) || failedMarkerSessionIds.contains(sid)) {
                        if (cleanedRedundantIds.contains(sid) && !failedMarkerSessionIds.contains(sid)) {
                            removeDraftDiscardMarkerOnIOQueue(sid)
                        }
                        continue
                    }

                    // Re-arbitrate Priority 1: Formal trip
                    when (val formalOutcome = recorderStore.findValidFormalTrip(sid)) {
                        is TripFileReadOutcome.IOFailure -> {
                            uncertainHighPrioritySessionIds.add(sid)
                            val msg = "孤立草稿恢复受阻：正式行程暂不可读，已保留证据（${formalOutcome.error.userFacingMessage}）"
                            recoveryErrors.add(msg)
                            if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                            continue
                        }
                        is TripFileReadOutcome.Valid -> {
                            // Formal trip exists -> NEVER delete formal trip, NEVER detach markers! Only clean redundant draft.
                            val draftCleanErr = removeDraftDirBestEffortStrictOnIOQueue(sid)
                            if (draftCleanErr != null) {
                                val msg = "正式行程已存在，冗余草稿补清失败（已保留草稿清理标记）：${deletionErrorDetail(draftCleanErr)}"
                                recoveryErrors.add(msg)
                                if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                            } else {
                                removeDraftDiscardMarkerOnIOQueue(sid)
                                cleanedRedundantIds.add(sid)
                            }
                            continue
                        }
                        is TripFileReadOutcome.Corrupted -> {
                            // Corrupted formal file present -> do NOT delete it and do NOT detach markers until resolved.
                            uncertainHighPrioritySessionIds.add(sid)
                            val msg = "孤立草稿恢复受阻：检测到损坏的正式行程文件，已保留现场与打点"
                            recoveryErrors.add(msg)
                            if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                            continue
                        }
                        is TripFileReadOutcome.NotFound -> Unit
                    }

                    // Re-arbitrate Priority 2: PendingRetry
                    when (val pendingOutcome = readPendingRetryRecordOnIOQueue(sid)) {
                        is TripFileReadOutcome.IOFailure -> {
                            uncertainHighPrioritySessionIds.add(sid)
                            val msg = "孤立草稿恢复受阻：待重试副本暂不可读，已保留证据（${pendingOutcome.error.userFacingMessage}）"
                            recoveryErrors.add(msg)
                            if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                            continue
                        }
                        is TripFileReadOutcome.Valid -> {
                            // PendingRetry exists -> NEVER delete PendingRetry, NEVER detach markers!
                            val dependsOnDraft = (pendingOutcome.value.frozenPacket?.lastFlushedSequence ?: 0) > 0
                            if (dependsOnDraft) {
                                // PendingRetry depends on draft track -> keep draft intact & retire invalid orphan-discard intent.
                                removeDraftDiscardMarkerOnIOQueue(sid)
                            } else {
                                // Independent PendingRetry -> only remove redundant draft, keep PendingRetry & markers intact.
                                val draftCleanErr = removeDraftDirBestEffortStrictOnIOQueue(sid)
                                if (draftCleanErr != null) {
                                    val msg = "独立待重试副本已存在，冗余草稿补清失败（已保留草稿清理标记）：${deletionErrorDetail(draftCleanErr)}"
                                    recoveryErrors.add(msg)
                                    if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                                } else {
                                    removeDraftDiscardMarkerOnIOQueue(sid)
                                    cleanedRedundantIds.add(sid)
                                }
                            }
                            continue
                        }
                        is TripFileReadOutcome.Corrupted -> {
                            uncertainHighPrioritySessionIds.add(sid)
                            val msg = "孤立草稿恢复受阻：检测到损坏的待重试文件，已保留现场与打点"
                            recoveryErrors.add(msg)
                            if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                            continue
                        }
                        is TripFileReadOutcome.NotFound -> Unit
                    }

                    // Confirmed true orphan draft (no formal trip and no PendingRetry):
                    val draftCleanErr = removeDraftDirBestEffortStrictOnIOQueue(sid)
                    if (draftCleanErr != null) {
                        val msg = "孤立草稿补清失败（已保留恢复标记）：${deletionErrorDetail(draftCleanErr)}"
                        recoveryErrors.add(msg)
                        if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                        continue
                    }

                    val detachErr = detachMarkersIfHookedOnIOQueue(sid)
                    if (detachErr != null) {
                        val msg = "孤立草稿打点解绑未完成（已保留草稿恢复标记，故障解除重启后将继续补偿）：${deletionErrorDetail(detachErr)}"
                        recoveryErrors.add(msg)
                        if (recoveryIOErrorMessage == null) recoveryIOErrorMessage = msg
                        continue
                    }

                    removeDraftDiscardMarkerOnIOQueue(sid)
                    cleanedRedundantIds.add(sid)
                }
            }
        }

        // 1. Scan formal `trip_*.json` files with strict validation.
        val formalScan = recorderStore.scanFormalTripFiles()
        val validFormalIds = formalScan.validBySessionId.keys.toMutableSet()

        val uncertainFormalPrefixes = HashSet<String>()
        var hasUnclassifiedFormalIOFailure = false
        for (failure in formalScan.ioFailures) {
            if (recoveryIOErrorMessage == null) {
                recoveryIOErrorMessage = failure.error.userFacingMessage
            }
            val prefix = failure.sessionIdPrefixHint
            if (prefix != null) {
                uncertainFormalPrefixes.add(prefix)
            } else {
                hasUnclassifiedFormalIOFailure = true
            }
        }

        for (corrupted in formalScan.corruptedFiles) {
            val qFile = recorderStore.quarantineItem(corrupted.file, nowSec = nowSec)
            if (qFile != null) {
                newQuarantined.add(
                    QuarantinedTripArtifact(
                        originalFileName = corrupted.file.name,
                        quarantinedFile = qFile,
                        reason = corrupted.reason
                    )
                )
            }
        }

        // 2. Scan `PendingRetries/*.json`
        val validPendingFromDisk = LinkedHashMap<String, PendingRetryTripRecord>()
        val uncertainPendingSessionIds = HashSet<String>()
        var hasUnclassifiedPendingIOFailure = false
        run {
            val retryFiles = try {
                fileSystem.contentsOfDirectory(pendingRetriesRootDir)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    hasUnclassifiedPendingIOFailure = true
                    if (recoveryIOErrorMessage == null) {
                        recoveryIOErrorMessage = TripPersistenceError.classify(t).userFacingMessage
                    }
                }
                emptyList()
            }
            for (file in retryFiles) {
                if (!file.extension.equals("json", ignoreCase = true)) continue
                val expectedId = file.nameWithoutExtension
                if (deletedSessionIds.contains(expectedId) || failedMarkerSessionIds.contains(expectedId)) continue

                val data = try {
                    fileSystem.readData(file)
                } catch (t: Throwable) {
                    if (TripPersistenceError.isFileNotFoundError(t)) continue
                    uncertainPendingSessionIds.add(expectedId)
                    uncertainHighPrioritySessionIds.add(expectedId)
                    if (recoveryIOErrorMessage == null) {
                        recoveryIOErrorMessage = TripPersistenceError.classify(t).userFacingMessage
                    }
                    continue
                }

                val raw = runCatching { String(data, Charsets.UTF_8) }.getOrNull()
                val record = raw?.let { TripJsonCodec.decodePendingRetryRecord(it) }
                if (record != null &&
                    record.id == expectedId &&
                    ((record.frozenPacket?.let { it.sessionId == expectedId && TripRecorderStore.isValidSummary(it.summary) } == true) ||
                        TripRecorderStore.isValidRecordedTrip(record.trip, expectedSessionId = expectedId))
                ) {
                    validPendingFromDisk[expectedId] = record
                } else {
                    val rawTrip = TripRecorderStore.decodeValidTrip(data, expectedSessionId = expectedId)
                    if (rawTrip != null) {
                        validPendingFromDisk[expectedId] = PendingRetryTripRecord(
                            trip = rawTrip,
                            retryCount = 0,
                            lastErrorMessage = "待重试保存的行程"
                        )
                    } else {
                        val qFile = recorderStore.quarantineItem(file, nowSec = nowSec)
                        if (qFile != null) {
                            newQuarantined.add(
                                QuarantinedTripArtifact(
                                    originalFileName = file.name,
                                    quarantinedFile = qFile,
                                    reason = "待重试副本 JSON 损坏或 sessionId 不匹配"
                                )
                            )
                        }
                    }
                }
            }
        }

        for ((sid, record) in validPendingFromDisk) {
            when {
                validFormalIds.contains(sid) -> {
                    cleanupSessionArtifactsOnIOQueue(sid)
                    pendingRetryRecordsBySessionId.remove(sid)
                    cleanedRedundantIds.add(sid)
                }
                hasUnclassifiedFormalIOFailure || uncertainFormalPrefixes.contains(sid.take(8)) -> {
                    uncertainHighPrioritySessionIds.add(sid)
                    pendingRetryRecordsBySessionId[sid] = record
                }
                record.frozenPacket != null -> {
                    val res = archiveFrozenPacketOnIOQueue(record.frozenPacket, initialAttempt = false)
                    if (res.isSuccess) {
                        validFormalIds.add(sid)
                        autoRecoveredIds.add(sid)
                    } else if (recoveryIOErrorMessage == null) {
                        recoveryIOErrorMessage = TripPersistenceError.classify(res.exceptionOrNull()!!).userFacingMessage
                    }
                }
                else -> {
                    val res = saveTripWithRetryOnIOQueue(record.trip, frozenPacket = null, initialAttempt = false)
                    if (res.isSuccess) {
                        validFormalIds.add(sid)
                        autoRecoveredIds.add(sid)
                    } else if (recoveryIOErrorMessage == null) {
                        recoveryIOErrorMessage = TripPersistenceError.classify(res.exceptionOrNull()!!).userFacingMessage
                    }
                }
            }
        }

        // 3. Scan `Drafts/<sessionId>/`
        val activeSessionId = sessionHub.currentSessionId
        val discoveredDrafts = LinkedHashMap<String, RecoverableTripDraft>()

        run {
            val draftDirs = try {
                fileSystem.contentsOfDirectory(draftsRootDir)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t) && recoveryIOErrorMessage == null) {
                    recoveryIOErrorMessage = TripPersistenceError.classify(t).userFacingMessage
                }
                emptyList()
            }

            for (dir in draftDirs) {
                val sid = dir.name
                if (deletedSessionIds.contains(sid) || failedMarkerSessionIds.contains(sid)) continue
                if (sid == activeSessionId) continue

                if (validFormalIds.contains(sid)) {
                    cleanupSessionArtifactsOnIOQueue(sid)
                    if (!cleanedRedundantIds.contains(sid)) {
                        cleanedRedundantIds.add(sid)
                    }
                    continue
                }

                if (pendingRetryRecordsBySessionId.containsKey(sid)) continue

                if (hasUnclassifiedFormalIOFailure ||
                    hasUnclassifiedPendingIOFailure ||
                    uncertainFormalPrefixes.contains(sid.take(8)) ||
                    uncertainPendingSessionIds.contains(sid)
                ) {
                    uncertainHighPrioritySessionIds.add(sid)
                }

                val metaFile = File(dir, "meta.json")
                val trackFile = File(dir, "track.jsonl")

                val metaData = try {
                    fileSystem.readData(metaFile)
                } catch (t: Throwable) {
                    if (TripPersistenceError.isFileNotFoundError(t)) {
                        val qFile = recorderStore.quarantineItem(dir, nowSec = nowSec)
                        if (qFile != null) {
                            newQuarantined.add(
                                QuarantinedTripArtifact(
                                    originalFileName = dir.name,
                                    quarantinedFile = qFile,
                                    reason = "草稿目录缺少 meta.json"
                                )
                            )
                        }
                    } else if (recoveryIOErrorMessage == null) {
                        recoveryIOErrorMessage = TripPersistenceError.classify(t).userFacingMessage
                    }
                    continue
                }

                val metaRaw = runCatching { String(metaData, Charsets.UTF_8) }.getOrNull()
                val meta = metaRaw?.let { TripJsonCodec.decodeTripDraftMeta(it) }
                if (meta == null || !meta.isValid || meta.sessionId != sid) {
                    val qFile = recorderStore.quarantineItem(dir, nowSec = nowSec)
                    if (qFile != null) {
                        newQuarantined.add(
                            QuarantinedTripArtifact(
                                originalFileName = dir.name,
                                quarantinedFile = qFile,
                                reason = "草稿 meta.json 校验失败或 sessionId 不一致"
                            )
                        )
                    }
                    continue
                }

                when (val trackOutcome = parseTrackJSONLOnIOQueue(trackFile, truncateCorruptedTail = true)) {
                    is TripFileReadOutcome.IOFailure -> {
                        if (recoveryIOErrorMessage == null) {
                            recoveryIOErrorMessage = trackOutcome.error.userFacingMessage
                        }
                        discoveredDrafts[sid] = RecoverableTripDraft(
                            sessionId = sid,
                            meta = meta,
                            trackPointCount = max(0, meta.checkpointSequence),
                            actualMaxSequence = max(0, meta.checkpointSequence),
                            hadCorruptedTrackTail = false
                        )
                    }
                    is TripFileReadOutcome.Corrupted -> {
                        if (recoveryIOErrorMessage == null) {
                            recoveryIOErrorMessage = TripPersistenceError.CorruptedFile(
                                trackFile.name,
                                trackOutcome.reason
                            ).userFacingMessage
                        }
                        discoveredDrafts[sid] = RecoverableTripDraft(
                            sessionId = sid,
                            meta = meta,
                            trackPointCount = max(0, meta.checkpointSequence),
                            actualMaxSequence = max(0, meta.checkpointSequence),
                            hadCorruptedTrackTail = true
                        )
                    }
                    is TripFileReadOutcome.NotFound -> {
                        if (meta.checkpointSequence > 0) {
                            if (recoveryIOErrorMessage == null) {
                                recoveryIOErrorMessage = TripPersistenceError.IOFailed(
                                    "草稿轨迹文件缺失（预期 ${meta.checkpointSequence} 点）"
                                ).userFacingMessage
                            }
                            discoveredDrafts[sid] = RecoverableTripDraft(
                                sessionId = sid,
                                meta = meta,
                                trackPointCount = meta.checkpointSequence,
                                actualMaxSequence = 0,
                                hadCorruptedTrackTail = false
                            )
                            continue
                        }
                        if (meta.distanceKm < config.effectiveMinimumRecoverableDistanceKm) {
                            runCatching { fileSystem.removeItem(dir) }
                            continue
                        }
                        diskTrackWatermarkBySessionId[sid] = 0
                        discoveredDrafts[sid] = RecoverableTripDraft(
                            sessionId = sid,
                            meta = meta,
                            trackPointCount = 0,
                            actualMaxSequence = 0,
                            hadCorruptedTrackTail = false
                        )
                    }
                    is TripFileReadOutcome.Valid -> {
                        val trackResult = trackOutcome.value
                        val trueMaxSeq = max(trackResult.maxValidSequence, 0)
                        diskTrackWatermarkBySessionId[sid] = trueMaxSeq

                        if (meta.checkpointSequence > 0 && trueMaxSeq < meta.checkpointSequence && recoveryIOErrorMessage == null) {
                            recoveryIOErrorMessage = TripPersistenceError.IOFailed(
                                "草稿轨迹不完整（磁盘 $trueMaxSeq 点，预期至少 ${meta.checkpointSequence} 点）"
                            ).userFacingMessage
                        }

                        if (meta.distanceKm < config.effectiveMinimumRecoverableDistanceKm && trackResult.points.isEmpty()) {
                            runCatching { fileSystem.removeItem(dir) }
                            continue
                        }

                        discoveredDrafts[sid] = RecoverableTripDraft(
                            sessionId = sid,
                            meta = meta,
                            trackPointCount = trackResult.points.size,
                            actualMaxSequence = trueMaxSeq,
                            hadCorruptedTrackTail = trackResult.hadCorruptedTail
                        )
                    }
                }
            }
        }

        recoverableDraftsBySessionId.clear()
        recoverableDraftsBySessionId.putAll(discoveredDrafts)
        if (newQuarantined.isNotEmpty()) {
            quarantinedArtifacts.addAll(newQuarantined)
        }
        if (recoveryIOErrorMessage != null) {
            lastErrorMessage = recoveryIOErrorMessage
        }
        emitStateOnIOQueue()

        val sortedDrafts = discoveredDrafts.values.sortedByDescending { it.startedAt }
        val sortedPending = pendingRetryRecordsBySessionId.values.sortedByDescending { it.createdAt }
        val allUncertainIds = LinkedHashSet<String>(uncertainHighPrioritySessionIds).apply {
            addAll(failedMarkerSessionIds)
        }
        return TripRecoveryReport(
            autoRecoveredTripIds = autoRecoveredIds,
            cleanedRedundantSessionIds = cleanedRedundantIds,
            recoverableDrafts = sortedDrafts,
            pendingFailedTrips = sortedPending,
            quarantinedArtifacts = newQuarantined,
            errors = recoveryErrors,
            validFormalTripIds = validFormalIds.toSet(),
            uncertainSessionIds = allUncertainIds,
            hasGlobalUncertainty = hasUnclassifiedFormalIOFailure || draftDiscardGlobalUncertainty
        )
    }

    /**
     * Unified production startup recovery chain:
     * 1. Runs [performStartupRecoveryOnIOQueue] as the single authoritative arbiter.
     * 2. Passes confirmed formal IDs, protected PendingRetry/draft IDs, and uncertain IDs into
     *    [TripManualMarkerStore.recoverUnboundLiveMarkersBarrier] so legacy/unbound markers are
     *    bound or detached strictly under coordinator authority.
     */
    fun performStartupRecoveryWithMarkersSync(
        markerStore: TripManualMarkerStore
    ): Pair<TripRecoveryReport, Result<TripManualMarkerStore.RecoveryReport>> {
        val report = performStartupRecoverySync()
        val protectedIds = LinkedHashSet<String>().apply {
            for (pending in report.pendingFailedTrips) add(pending.id)
            for (draft in report.recoverableDrafts) add(draft.sessionId)
        }
        val markerRes = markerStore.recoverUnboundLiveMarkersBarrier(
            archivedTripIds = report.validFormalTripIds,
            discardedSessionIds = emptySet(),
            protectedSessionIds = protectedIds,
            uncertainSessionIds = report.uncertainSessionIds,
            hasGlobalUncertainty = report.hasGlobalUncertainty
        )
        return report to markerRes
    }

    fun performStartupRecoveryWithMarkersAsync(
        markerStore: TripManualMarkerStore,
        completion: ((TripRecoveryReport, Result<TripManualMarkerStore.RecoveryReport>) -> Unit)? = null
    ) {
        ioExecutor.execute {
            val report = performStartupRecoveryOnIOQueue(nowSec = System.currentTimeMillis() / 1000.0)
            val protectedIds = LinkedHashSet<String>().apply {
                for (pending in report.pendingFailedTrips) add(pending.id)
                for (draft in report.recoverableDrafts) add(draft.sessionId)
            }
            val markerRes = markerStore.recoverUnboundLiveMarkersBarrier(
                archivedTripIds = report.validFormalTripIds,
                discardedSessionIds = emptySet(),
                protectedSessionIds = protectedIds,
                uncertainSessionIds = report.uncertainSessionIds,
                hasGlobalUncertainty = report.hasGlobalUncertainty
            )
            completion?.invoke(report, markerRes)
        }
    }

    // MARK: - User Actions: Recover Draft / Discard Draft / Manual Retry

    fun recoverDraftAsync(
        sessionId: String,
        completion: ((Result<RecordedTrip>) -> Unit)? = null
    ) {
        ioExecutor.execute {
            val result = recoverDraftOnIOQueue(sessionId)
            completion?.invoke(result)
        }
    }

    fun recoverDraftSync(sessionId: String): Result<RecordedTrip> =
        ioExecutor.submit<Result<RecordedTrip>> {
            recoverDraftOnIOQueue(sessionId)
        }.get()

    private fun recoverDraftOnIOQueue(sessionId: String): Result<RecordedTrip> {
        when (val tomb = readLocalDeletionMarkerOnIOQueue(sessionId)) {
            is LocalDeletionMarkerReadOutcome.Loaded ->
                return Result.failure(TripPersistenceError.IOFailed("该行程已被用户删除，无法恢复"))
            is LocalDeletionMarkerReadOutcome.IOFailure -> {
                lastErrorMessage = "无法确认删除标记状态，已暂停恢复以防止误恢复已删除行程：${deletionErrorDetail(tomb.error)}"
                emitStateOnIOQueue()
                return Result.failure(tomb.error)
            }
            LocalDeletionMarkerReadOutcome.NotFound -> Unit
        }

        // Priority 1: Always re-check formal trip on disk before writing from lower-priority draft.
        when (val existingOutcome = recorderStore.findValidFormalTrip(sessionId)) {
            is TripFileReadOutcome.Valid -> {
                archivedSuccessSessionIds.add(sessionId)
                uncertainHighPrioritySessionIds.remove(sessionId)
                activeRetryFutures.remove(sessionId)?.cancel(false)
                pendingRetryRecordsBySessionId.remove(sessionId)
                recoverableDraftsBySessionId.remove(sessionId)
                cleanupSessionArtifactsOnIOQueue(sessionId)
                if (pendingRetryRecordsBySessionId.isEmpty()) {
                    lastErrorMessage = null
                }
                emitStateOnIOQueue()
                return Result.success(existingOutcome.value)
            }
            is TripFileReadOutcome.IOFailure -> {
                uncertainHighPrioritySessionIds.add(sessionId)
                lastErrorMessage = existingOutcome.error.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(existingOutcome.error)
            }
            is TripFileReadOutcome.NotFound, is TripFileReadOutcome.Corrupted -> Unit
        }

        // Priority 2: Always re-check PendingRetry (memory & disk) before falling back to lower-priority draft.
        when (val pendingOutcome = readPendingRetryRecordOnIOQueue(sessionId)) {
            is TripFileReadOutcome.IOFailure -> {
                uncertainHighPrioritySessionIds.add(sessionId)
                lastErrorMessage = pendingOutcome.error.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(pendingOutcome.error)
            }
            is TripFileReadOutcome.Valid -> {
                val pendingRecord = pendingOutcome.value
                pendingRetryRecordsBySessionId[sessionId] = pendingRecord
                val fp = pendingRecord.frozenPacket
                return if (fp != null) {
                    archiveFrozenPacketOnIOQueue(fp, initialAttempt = false)
                } else {
                    saveTripWithRetryOnIOQueue(pendingRecord.trip, frozenPacket = null, initialAttempt = false)
                }
            }
            is TripFileReadOutcome.Corrupted -> {
                val retryFile = pendingRetryFile(sessionId)
                val qFile = recorderStore.quarantineItem(retryFile)
                if (qFile != null) {
                    quarantinedArtifacts.add(
                        QuarantinedTripArtifact(
                            originalFileName = retryFile.name,
                            quarantinedFile = qFile,
                            reason = pendingOutcome.reason
                        )
                    )
                }
            }
            is TripFileReadOutcome.NotFound -> Unit
        }

        val metaFile = draftMetaFile(sessionId)
        val trackFile = draftTrackFile(sessionId)

        val meta: TripDraftMeta = recoverableDraftsBySessionId[sessionId]?.meta ?: run {
            val data = try {
                fileSystem.readData(metaFile)
            } catch (t: Throwable) {
                val err = TripPersistenceError.classify(t)
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(err)
            }
            val raw = runCatching { String(data, Charsets.UTF_8) }.getOrNull()
            val decoded = raw?.let { TripJsonCodec.decodeTripDraftMeta(it) }
            if (decoded == null || !decoded.isValid || decoded.sessionId != sessionId) {
                val err = TripPersistenceError.CorruptedFile(metaFile.name, "草稿元数据校验失败")
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(err)
            }
            decoded
        }

        val trackPoints: List<TripTrackPoint> = when (val trackOutcome = parseTrackJSONLOnIOQueue(trackFile, truncateCorruptedTail = true)) {
            is TripFileReadOutcome.IOFailure -> {
                lastErrorMessage = trackOutcome.error.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(trackOutcome.error)
            }
            is TripFileReadOutcome.Corrupted -> {
                val err = TripPersistenceError.CorruptedFile(trackFile.name, trackOutcome.reason)
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(err)
            }
            is TripFileReadOutcome.NotFound -> {
                if (meta.checkpointSequence > 0) {
                    val err = TripPersistenceError.IOFailed("草稿轨迹文件缺失（预期 ${meta.checkpointSequence} 点）")
                    lastErrorMessage = err.userFacingMessage
                    emitStateOnIOQueue()
                    return Result.failure(err)
                }
                emptyList()
            }
            is TripFileReadOutcome.Valid -> {
                val parsed = trackOutcome.value
                if (meta.checkpointSequence > 0 && parsed.maxValidSequence < meta.checkpointSequence) {
                    val err = TripPersistenceError.IOFailed(
                        "草稿轨迹不完整（磁盘 ${parsed.maxValidSequence} 点，预期至少 ${meta.checkpointSequence} 点）"
                    )
                    lastErrorMessage = err.userFacingMessage
                    emitStateOnIOQueue()
                    return Result.failure(err)
                }
                parsed.points.map { it.point }
            }
        }

        val summary = meta.makeArchiveSummary(reason = "crash_recovery")
        val trip = RecordedTrip(summary = summary, trackPoints = trackPoints)
        return saveTripWithRetryOnIOQueue(trip, frozenPacket = null, initialAttempt = true)
    }

    fun discardDraftAsync(
        sessionId: String,
        forceDiscardWholeTrip: Boolean = false,
        completion: ((Result<Unit>) -> Unit)? = null
    ) {
        ioExecutor.execute {
            val result = discardDraftOnIOQueue(sessionId = sessionId, forceDiscardWholeTrip = forceDiscardWholeTrip)
            completion?.invoke(result)
        }
    }

    fun discardDraftSync(
        sessionId: String,
        forceDiscardWholeTrip: Boolean = false
    ): Result<Unit> = ioExecutor.submit<Result<Unit>> {
        discardDraftOnIOQueue(sessionId = sessionId, forceDiscardWholeTrip = forceDiscardWholeTrip)
    }.get()

    private fun discardDraftOnIOQueue(
        sessionId: String,
        forceDiscardWholeTrip: Boolean
    ): Result<Unit> {
        if (forceDiscardWholeTrip) {
            val formalCheck = recorderStore.findValidFormalTrip(sessionId)
            if (formalCheck is TripFileReadOutcome.IOFailure) {
                uncertainHighPrioritySessionIds.add(sessionId)
                lastErrorMessage = "放弃整趟行程受阻（删除未提交，原始数据已保留）：正式行程暂不可读（${deletionErrorDetail(formalCheck.error)}）"
                emitStateOnIOQueue()
                return Result.failure(formalCheck.error)
            }
            val pendingCheck = readPendingRetryRecordOnIOQueue(sessionId)
            if (pendingCheck is TripFileReadOutcome.IOFailure) {
                uncertainHighPrioritySessionIds.add(sessionId)
                lastErrorMessage = "放弃整趟行程受阻（删除未提交，原始数据已保留）：待重试副本暂不可读（${deletionErrorDetail(pendingCheck.error)}）"
                emitStateOnIOQueue()
                return Result.failure(pendingCheck.error)
            }

            // R6-02a / R6-02b: Inspect existing local deletion marker before starting a new cloud transaction.
            val existingAttributedMarker: LocalDeletionMarkerRecord? = when (val markerRead = readLocalDeletionMarkerOnIOQueue(sessionId)) {
                is LocalDeletionMarkerReadOutcome.IOFailure -> {
                    lastErrorMessage = "放弃整趟行程未提交（无法读取现有删除标记，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(markerRead.error)}"
                    emitStateOnIOQueue()
                    return Result.failure(markerRead.error)
                }
                is LocalDeletionMarkerReadOutcome.Loaded ->
                    if (markerRead.marker.hasAttributedTransaction) markerRead.marker else null
                is LocalDeletionMarkerReadOutcome.NotFound -> null
            }

            // R7-01: Classify cross-scope vs same-scope retry BEFORE calling `prepare`.
            val cloudHooks = synchronized(callbackLock) { _cloudDeletionHooks }
            val rawTxContext = cloudHooks?.begin?.invoke(sessionId)
            val preserveCrossScopeMarker = (existingAttributedMarker != null && existingAttributedMarker.scopeId != rawTxContext?.scopeId)
            val reuseSameScope = (!preserveCrossScopeMarker && existingAttributedMarker != null && existingAttributedMarker.scopeId == rawTxContext?.scopeId)
            val txContext: TripDeleteTransactionContext? = when {
                preserveCrossScopeMarker -> null
                reuseSameScope && rawTxContext != null && !existingAttributedMarker?.transactionId.isNullOrBlank() ->
                    rawTxContext.copy(transactionId = existingAttributedMarker!!.transactionId!!)
                else -> rawTxContext
            }
            if (cloudHooks != null && txContext != null) {
                try {
                    cloudHooks.prepare(txContext)
                } catch (t: Throwable) {
                    val err = TripPersistenceError.classify(t)
                    lastErrorMessage = "放弃整趟行程未提交（云同步删除事务准备失败，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(err)}"
                    emitStateOnIOQueue()
                    return Result.failure(err)
                }
            }

            val localMarkerCommittedForCurrentTx: Boolean
            if (preserveCrossScopeMarker) {
                localMarkerCommittedForCurrentTx = false
            } else {
                val tombstoneError = writeDeletionTombstoneOnIOQueue(
                    sessionId = sessionId,
                    scopeId = txContext?.scopeId,
                    transactionId = txContext?.transactionId,
                    stage = "local_delete_intent"
                )
                if (tombstoneError != null) {
                    if (cloudHooks != null && txContext != null) {
                        if (reuseSameScope) {
                            runCatching { cloudHooks.releaseActive?.invoke(txContext) }
                        } else {
                            runCatching { cloudHooks.rollback(txContext) }
                                .onFailure { runCatching { cloudHooks.releaseActive?.invoke(txContext) } }
                        }
                    }
                    lastErrorMessage = "放弃整趟行程未提交（删除标记写入失败，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(tombstoneError)}"
                    emitStateOnIOQueue()
                    return Result.failure(tombstoneError)
                }
                localMarkerCommittedForCurrentTx = true
            }

            try {
                recorderStore.delete(sessionId, notifySyncHooks = (cloudHooks == null && !preserveCrossScopeMarker))
            } catch (t: Throwable) {
                val err = TripPersistenceError.classify(t)
                if (cloudHooks != null && txContext != null) {
                    if (localMarkerCommittedForCurrentTx) {
                        runCatching { cloudHooks.releaseActive?.invoke(txContext) }
                    } else {
                        runCatching { cloudHooks.rollback(txContext) }
                            .onFailure { runCatching { cloudHooks.releaseActive?.invoke(txContext) } }
                    }
                }
                val tombstonePersisted = localMarkerCommittedForCurrentTx ||
                    preserveCrossScopeMarker ||
                    deletionMarkerPreservedOnIOQueue(sessionId, step2Succeeded = localMarkerCommittedForCurrentTx)
                lastErrorMessage = if (tombstonePersisted) {
                    "放弃整趟行程时正式文件清理失败（已记录防恢复删除标记，后续重启或重试将继续补清）：${deletionErrorDetail(err)}"
                } else {
                    "放弃整趟行程未提交（删除标记未落盘，原始数据已保留，请排查磁盘空间或权限后重试）：${deletionErrorDetail(err)}"
                }
                emitStateOnIOQueue()
                return Result.failure(err)
            }

            var cloudCommitError: TripPersistenceError? = null
            if (cloudHooks != null && txContext != null) {
                try {
                    cloudHooks.commit(txContext)
                } catch (t: Throwable) {
                    cloudCommitError = TripPersistenceError.classify(t)
                    runCatching { cloudHooks.releaseActive?.invoke(txContext) }
                }
            }

            if (preserveCrossScopeMarker) {
                val origScope = existingAttributedMarker?.scopeId
                val origTx = existingAttributedMarker?.transactionId
                if (!origScope.isNullOrBlank() && !origTx.isNullOrBlank()) {
                    try {
                        TripSyncOutboxStore(recorderStore.storageDir, fileSystem).promotePreparedDeletionIfMatching(
                            sessionId = sessionId,
                            scopeId = origScope,
                            transactionId = origTx
                        )
                    } catch (t: Throwable) {
                        if (cloudCommitError == null) {cloudCommitError = TripPersistenceError.classify(t)}
                    }
                }
            }

            activeRetryFutures.remove(sessionId)?.cancel(false)
            pendingRetryRecordsBySessionId.remove(sessionId)
            recoverableDraftsBySessionId.remove(sessionId)
            archivedSuccessSessionIds.remove(sessionId)
            uncertainHighPrioritySessionIds.remove(sessionId)
            clearDraftMemoryCachesOnIOQueue(sessionId)

            val auxError = tryRemoveAuxiliaryArtifactsStrictOnIOQueue(sessionId)
            if (auxError != null || cloudCommitError != null) {
                val tombstonePersisted = deletionMarkerPreservedOnIOQueue(
                    sessionId,
                    step2Succeeded = localMarkerCommittedForCurrentTx || preserveCrossScopeMarker
                )
                val primaryError = auxError ?: cloudCommitError!!
                lastErrorMessage = when {
                    auxError != null && tombstonePersisted ->
                        "放弃整趟行程时辅助缓存清理失败（已记录防恢复删除标记，后续重启或重试将继续补清）：${deletionErrorDetail(auxError)}"
                    auxError != null ->
                        "放弃整趟行程未完全提交（删除标记未落盘，辅助缓存清理失败，请排查磁盘空间或权限后重试）：${deletionErrorDetail(auxError)}"
                    tombstonePersisted ->
                        "放弃整趟行程本地已删除，但云同步删除事务提交失败（已保留删除标记，后续重启或同步将继续补提）：${deletionErrorDetail(primaryError)}"
                    else ->
                        "放弃整趟行程本地已删除，但云同步删除事务提交失败且删除标记未落盘，请检查存储后重试：${deletionErrorDetail(primaryError)}"
                }
                emitStateOnIOQueue()
                return Result.failure(primaryError)
            }

            val markerDetachError = detachMarkersIfHookedOnIOQueue(sessionId)
            if (markerDetachError != null) {
                lastErrorMessage = "放弃整趟行程时手动打点解绑失败（已保留删除标记，故障解除重启或重试将继续补偿）：${deletionErrorDetail(markerDetachError)}"
                emitStateOnIOQueue()
                return Result.failure(markerDetachError)
            }

            removeDeletionTombstoneOnIOQueue(sessionId)
            if (pendingRetryRecordsBySessionId.isEmpty()) {
                lastErrorMessage = null
            }
            emitStateOnIOQueue()
            return Result.success(Unit)
        }

        // Priority 1: Always re-arbitrate formal trip before any destructive cleanup.
        when (val formalOutcome = recorderStore.findValidFormalTrip(sessionId)) {
            is TripFileReadOutcome.IOFailure -> {
                uncertainHighPrioritySessionIds.add(sessionId)
                lastErrorMessage = "放弃草稿受阻：正式行程暂不可读（${formalOutcome.error.userFacingMessage}）"
                emitStateOnIOQueue()
                return Result.failure(formalOutcome.error)
            }
            is TripFileReadOutcome.Valid -> {
                // Formal trip exists -> only remove redundant draft, NEVER detach manual markers!
                try {
                    fileSystem.removeItem(draftDirectory(sessionId))
                } catch (t: Throwable) {
                    if (!TripPersistenceError.isFileNotFoundError(t)) {
                        val err = TripPersistenceError.classify(t)
                        lastErrorMessage = "放弃草稿失败：${err.userFacingMessage}"
                        emitStateOnIOQueue()
                        return Result.failure(err)
                    }
                }
                recoverableDraftsBySessionId.remove(sessionId)
                clearDraftMemoryCachesOnIOQueue(sessionId)
                if (pendingRetryRecordsBySessionId.isEmpty()) {
                    lastErrorMessage = null
                }
                emitStateOnIOQueue()
                return Result.success(Unit)
            }
            is TripFileReadOutcome.NotFound, is TripFileReadOutcome.Corrupted -> Unit
        }

        // Priority 2: Always re-arbitrate PendingRetry (memory & disk) before touching draft track files.
        var hasIndependentPendingRetry = false
        when (val pendingOutcome = readPendingRetryRecordOnIOQueue(sessionId)) {
            is TripFileReadOutcome.IOFailure -> {
                uncertainHighPrioritySessionIds.add(sessionId)
                lastErrorMessage = "放弃草稿受阻：待重试副本暂不可读，已保护草稿避免丢失完整轨迹（${pendingOutcome.error.userFacingMessage}）"
                emitStateOnIOQueue()
                return Result.failure(pendingOutcome.error)
            }
            is TripFileReadOutcome.Valid -> {
                val pendingRecord = pendingOutcome.value
                pendingRetryRecordsBySessionId[sessionId] = pendingRecord
                val dependsOnDraftTrack = (pendingRecord.frozenPacket?.lastFlushedSequence ?: 0) > 0
                if (dependsOnDraftTrack) {
                    val err = TripPersistenceError.IOFailed(
                        "该草稿正被待重试行程的完整轨迹依赖，无法单独放弃；如需放弃整趟行程请明确确认"
                    )
                    lastErrorMessage = err.userFacingMessage
                    emitStateOnIOQueue()
                    return Result.failure(err)
                }
                hasIndependentPendingRetry = true
            }
            is TripFileReadOutcome.NotFound, is TripFileReadOutcome.Corrupted -> Unit
        }

        if (hasIndependentPendingRetry) {
            // Independent PendingRetry still exists -> only remove redundant draft, NEVER detach manual markers!
            try {
                fileSystem.removeItem(draftDirectory(sessionId))
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    val err = TripPersistenceError.classify(t)
                    lastErrorMessage = "放弃草稿失败：${err.userFacingMessage}"
                    emitStateOnIOQueue()
                    return Result.failure(err)
                }
            }
            recoverableDraftsBySessionId.remove(sessionId)
            clearDraftMemoryCachesOnIOQueue(sessionId)
            emitStateOnIOQueue()
            return Result.success(Unit)
        }

        // True orphan draft / short-trip discard (no formal trip and no pending retry):
        // Persist dedicated orphan-draft intent in `DraftDiscards/<sessionId>.draftdiscard`
        // (strictly isolated from whole-trip `Deleted/` so startup recovery NEVER deletes a formal trip
        // or PendingRetry that appears before restart and NEVER triggers cloud deletion).
        val hasMarkerHook = synchronized(callbackLock) { _markerDetachHook != null }
        if (hasMarkerHook) {
            val draftMarkerError = writeDraftDiscardMarkerOnIOQueue(sessionId)
            if (draftMarkerError != null) {
                lastErrorMessage = "放弃草稿未提交（持久化草稿清理标记写入失败，已保留现场）：${deletionErrorDetail(draftMarkerError)}"
                emitStateOnIOQueue()
                return Result.failure(draftMarkerError)
            }
        }

        val draftCleanErr = removeDraftDirBestEffortStrictOnIOQueue(sessionId)
        if (draftCleanErr != null) {
            lastErrorMessage = "放弃草稿失败：${draftCleanErr.userFacingMessage}"
            emitStateOnIOQueue()
            return Result.failure(draftCleanErr)
        }
        recoverableDraftsBySessionId.remove(sessionId)
        clearDraftMemoryCachesOnIOQueue(sessionId)

        val markerDetachError = detachMarkersIfHookedOnIOQueue(sessionId)
        if (markerDetachError != null) {
            lastErrorMessage = "放弃草稿时手动打点解绑失败（已保留草稿恢复标记，重启后将继续补偿）：${deletionErrorDetail(markerDetachError)}"
            emitStateOnIOQueue()
            return Result.failure(markerDetachError)
        }

        if (hasMarkerHook) {
            removeDraftDiscardMarkerOnIOQueue(sessionId)
        }
        if (pendingRetryRecordsBySessionId.isEmpty()) {
            lastErrorMessage = null
        }
        emitStateOnIOQueue()
        return Result.success(Unit)
    }

    private fun writeDraftDiscardMarkerOnIOQueue(sessionId: String): TripPersistenceError? {
        return try {
            fileSystem.createDirectory(draftDiscardsRootDir, fileProtection = false)
            val escaped = sessionId.replace("\\", "\\\\").replace("\"", "\\\"")
            val payload = """{"schemaVersion":1,"sessionId":"$escaped","scope":"orphan_draft_only"}"""
            fileSystem.writeAtomic(
                data = payload.toByteArray(Charsets.UTF_8),
                to = draftDiscardMarkerFile(sessionId),
                fileProtection = false
            )
            null
        } catch (t: Throwable) {
            TripPersistenceError.classify(t)
        }
    }

    private fun removeDraftDiscardMarkerOnIOQueue(sessionId: String) {
        try {
            fileSystem.removeItem(draftDiscardMarkerFile(sessionId))
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                // Best-effort cleanup after committed completion; next startup is idempotent.
            }
        }
    }

    private fun removeDraftDirBestEffortStrictOnIOQueue(sessionId: String): TripPersistenceError? {
        return try {
            fileSystem.removeItem(draftDirectory(sessionId))
            null
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) null else TripPersistenceError.classify(t)
        }
    }

    fun retryFailedTripAsync(
        sessionId: String,
        completion: ((Result<RecordedTrip>) -> Unit)? = null
    ) {
        ioExecutor.execute {
            val result = retryFailedTripOnIOQueue(sessionId)
            completion?.invoke(result)
        }
    }

    fun retryFailedTripSync(sessionId: String): Result<RecordedTrip> =
        ioExecutor.submit<Result<RecordedTrip>> {
            retryFailedTripOnIOQueue(sessionId)
        }.get()

    private fun retryFailedTripOnIOQueue(sessionId: String): Result<RecordedTrip> {
        when (val tomb = readLocalDeletionMarkerOnIOQueue(sessionId)) {
            is LocalDeletionMarkerReadOutcome.Loaded ->
                return Result.failure(TripPersistenceError.IOFailed("该行程已被用户删除，无需重试"))
            is LocalDeletionMarkerReadOutcome.IOFailure -> {
                lastErrorMessage = "无法确认删除标记状态，已暂停重试以防止误恢复已删除行程：${deletionErrorDetail(tomb.error)}"
                emitStateOnIOQueue()
                return Result.failure(tomb.error)
            }
            LocalDeletionMarkerReadOutcome.NotFound -> Unit
        }

        activeRetryFutures.remove(sessionId)?.cancel(false)

        // Priority 1: Re-check disk formal trip before retrying.
        when (val existingOutcome = recorderStore.findValidFormalTrip(sessionId)) {
            is TripFileReadOutcome.Valid -> {
                archivedSuccessSessionIds.add(sessionId)
                uncertainHighPrioritySessionIds.remove(sessionId)
                pendingRetryRecordsBySessionId.remove(sessionId)
                recoverableDraftsBySessionId.remove(sessionId)
                cleanupSessionArtifactsOnIOQueue(sessionId)
                if (pendingRetryRecordsBySessionId.isEmpty()) {
                    lastErrorMessage = null
                }
                emitStateOnIOQueue()
                return Result.success(existingOutcome.value)
            }
            is TripFileReadOutcome.IOFailure -> {
                uncertainHighPrioritySessionIds.add(sessionId)
                lastErrorMessage = existingOutcome.error.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(existingOutcome.error)
            }
            is TripFileReadOutcome.NotFound, is TripFileReadOutcome.Corrupted -> Unit
        }

        val record = when (val pendingOutcome = readPendingRetryRecordOnIOQueue(sessionId)) {
            is TripFileReadOutcome.Valid -> pendingOutcome.value
            is TripFileReadOutcome.IOFailure -> {
                uncertainHighPrioritySessionIds.add(sessionId)
                lastErrorMessage = pendingOutcome.error.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(pendingOutcome.error)
            }
            is TripFileReadOutcome.Corrupted -> {
                val err = TripPersistenceError.CorruptedFile(pendingRetryFile(sessionId).name, pendingOutcome.reason)
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(err)
            }
            is TripFileReadOutcome.NotFound -> {
                val err = TripPersistenceError.IOFailed("未找到待重试行程记录")
                lastErrorMessage = err.userFacingMessage
                emitStateOnIOQueue()
                return Result.failure(err)
            }
        }

        val fp = record.frozenPacket
        return if (fp != null) {
            archiveFrozenPacketOnIOQueue(fp, initialAttempt = false)
        } else {
            saveTripWithRetryOnIOQueue(record.trip, frozenPacket = null, initialAttempt = false)
        }
    }

    // MARK: - track.jsonl Parser & Corrupted Tail Truncation

    fun readTrackJSONL(file: File, truncateCorruptedTail: Boolean = false): TripFileReadOutcome<TrackJSONLParseResult> =
        ioExecutor.submit<TripFileReadOutcome<TrackJSONLParseResult>> {
            parseTrackJSONLOnIOQueue(file, truncateCorruptedTail = truncateCorruptedTail)
        }.get()

    fun parseTrackJSONL(file: File, truncateCorruptedTail: Boolean = false): TrackJSONLParseResult {
        return when (val outcome = readTrackJSONL(file, truncateCorruptedTail = truncateCorruptedTail)) {
            is TripFileReadOutcome.Valid -> outcome.value
            is TripFileReadOutcome.NotFound,
            is TripFileReadOutcome.Corrupted,
            is TripFileReadOutcome.IOFailure -> TrackJSONLParseResult(
                points = emptyList(),
                maxValidSequence = 0,
                validByteLength = 0L,
                hadCorruptedTail = false
            )
        }
    }

    private fun parseTrackJSONLOnIOQueue(
        file: File,
        truncateCorruptedTail: Boolean
    ): TripFileReadOutcome<TrackJSONLParseResult> {
        val rawData = try {
            fileSystem.readData(file)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) return TripFileReadOutcome.NotFound
            return TripFileReadOutcome.IOFailure(TripPersistenceError.classify(t))
        }

        if (rawData.isEmpty()) {
            return TripFileReadOutcome.Valid(
                TrackJSONLParseResult(emptyList(), maxValidSequence = 0, validByteLength = 0L, hadCorruptedTail = false)
            )
        }

        val points = mutableListOf<SequencedTripTrackPoint>()
        var maxValidSeq = 0
        var validByteLength = 0L
        var hadCorruptedTail = false

        var lineStart = 0
        val end = rawData.size
        var lineNumber = 0

        fun hasRemainingNonEmptyContent(fromIdx: Int): Boolean {
            var cursor = fromIdx
            while (cursor < end) {
                val b = rawData[cursor].toInt() and 0xFF
                if (b != 0x0A && b != 0x0D && b != 0x20 && b != 0x09) {
                    return true
                }
                cursor++
            }
            return false
        }

        while (lineStart < end) {
            lineNumber++
            var newlineIdx = lineStart
            while (newlineIdx < end && (rawData[newlineIdx].toInt() and 0xFF) != 0x0A) {
                newlineIdx++
            }
            val hasNewline = newlineIdx < end
            val lineEnd = if (newlineIdx > lineStart && (rawData[newlineIdx - 1].toInt() and 0xFF) == 0x0D) {
                newlineIdx - 1
            } else {
                newlineIdx
            }
            val nextLineStart = if (hasNewline) newlineIdx + 1 else end

            // P0-2: Every committed JSONL record MUST be terminated by '\n'.
            if (!hasNewline) {
                if (lineEnd > lineStart || newlineIdx > lineStart) {
                    hadCorruptedTail = true
                }
                break
            }

            if (lineEnd == lineStart) {
                validByteLength = nextLineStart.toLong()
                lineStart = nextLineStart
                continue
            }

            val isTrailingLine = !hasRemainingNonEmptyContent(nextLineStart)
            val lineText = runCatching { String(rawData, lineStart, lineEnd - lineStart, Charsets.UTF_8) }.getOrNull()
            val decoded = lineText?.let { TripJsonCodec.decodeSequencedTrackPoint(it) }

            val isValidPoint = decoded != null &&
                decoded.seq >= 1 &&
                decoded.point.timestamp.isFinite() &&
                decoded.point.latitude.isFinite() &&
                decoded.point.longitude.isFinite() &&
                decoded.point.altitudeMeters.isFinite() &&
                decoded.point.speedKmh.isFinite() &&
                (decoded.point.powerWatts == null || decoded.point.powerWatts.isFinite())

            if (!isValidPoint) {
                // P1-1: Only a trailing incomplete line may be safely truncated.
                if (isTrailingLine) {
                    hadCorruptedTail = true
                    break
                } else {
                    return TripFileReadOutcome.Corrupted(
                        "草稿轨迹第 $lineNumber 行中间损坏（后续仍有轨迹数据），已保留原始文件禁止截断"
                    )
                }
            }

            when {
                decoded.seq == maxValidSeq + 1 -> {
                    points.add(decoded)
                    maxValidSeq = decoded.seq
                    validByteLength = nextLineStart.toLong()
                }
                decoded.seq <= maxValidSeq -> {
                    validByteLength = nextLineStart.toLong()
                }
                else -> {
                    if (isTrailingLine) {
                        hadCorruptedTail = true
                        break
                    } else {
                        return TripFileReadOutcome.Corrupted(
                            "草稿轨迹第 $lineNumber 行序号不连续（预期 ${maxValidSeq + 1}，实际 ${decoded.seq}），已保留原始文件禁止截断"
                        )
                    }
                }
            }

            lineStart = nextLineStart
        }

        if (hadCorruptedTail && truncateCorruptedTail) {
            try {
                fileSystem.truncateFile(file, validByteLength)
                com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.warn(
                    module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.TRIP_IO,
                    event = "corrupt_tail_truncated",
                    message = "已截断草稿轨迹尾部损坏行",
                    kv = mapOf(
                        "file" to file.name,
                        "validBytes" to validByteLength.toString(),
                        "maxSeq" to maxValidSeq.toString()
                    )
                )
            } catch (t: Throwable) {
                return TripFileReadOutcome.IOFailure(TripPersistenceError.classify(t))
            }
        }

        return TripFileReadOutcome.Valid(
            TrackJSONLParseResult(
                points = points,
                maxValidSequence = maxValidSeq,
                validByteLength = validByteLength,
                hadCorruptedTail = hadCorruptedTail
            )
        )
    }

    // MARK: - State Publishing

    private fun makeStateSnapshotOnIOQueue(): TripPersistenceCoordinatorState =
        TripPersistenceCoordinatorState(
            recoverableDrafts = recoverableDraftsBySessionId.values.sortedByDescending { it.startedAt },
            pendingFailedTrips = pendingRetryRecordsBySessionId.values.sortedByDescending { it.createdAt },
            quarantinedArtifacts = quarantinedArtifacts.toList(),
            lastErrorMessage = lastErrorMessage
        )

    private fun emitStateOnIOQueue() {
        val state = makeStateSnapshotOnIOQueue()
        val callback = synchronized(callbackLock) { _onStateChanged }
        callback?.invoke(state)
    }

    private fun emitTripSavedOnIOQueue(trip: RecordedTrip) {
        val callback = synchronized(callbackLock) { _onTripSaved }
        callback?.invoke(trip)
    }

    companion object {
        const val DEFAULT_LIFECYCLE_FLUSH_TIMEOUT_MS: Long = 800L
        const val DEFAULT_LIFECYCLE_FLUSH_DEDUP_WINDOW_MS: Long = 1_000L

        /**
         * Independent error-detail formatter for deletion / tombstone paths.
         * Explicitly NEVER mentions `"待重试队列"` or `"暂存"`.
         */
        fun deletionErrorDetail(error: TripPersistenceError): String = when (error) {
            is TripPersistenceError.OutOfSpace -> "设备存储空间不足，请清理空间后重试"
            is TripPersistenceError.PermissionDenied -> "存储权限或系统文件保护受限，请解锁设备或检查权限后重试"
            is TripPersistenceError.EncodingFailed -> "数据编码失败"
            is TripPersistenceError.CorruptedFile ->
                if (error.reason.isNotBlank()) "文件损坏（${error.fileName}：${error.reason}）" else "文件损坏（${error.fileName}）"
            is TripPersistenceError.IOFailed -> if (error.detail.isEmpty()) "磁盘读写失败" else error.detail
        }
    }
}
