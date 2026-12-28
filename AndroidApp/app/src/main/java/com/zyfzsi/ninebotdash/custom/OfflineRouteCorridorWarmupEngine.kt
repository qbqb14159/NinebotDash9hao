// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.graphics.Bitmap
import android.os.SystemClock
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesPack
import com.zyfzsi.ninebotdash.core.custom.MBTilesCoordinateSystem
import com.zyfzsi.ninebotdash.core.custom.OfflineCorridorPlanner
import com.zyfzsi.ninebotdash.core.custom.OfflineCorridorWarmupConfig
import com.zyfzsi.ninebotdash.core.custom.OfflineCorridorWarmupStatus
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import com.zyfzsi.ninebotdash.nav.AndroidDarkMapTileManager
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlin.math.max

/**
 * Pure-JVM bounded lookahead corridor warmup & LRU/TTL cache core (generic over tile payload [T]).
 * - Single serial session coordinator owns navigation lifecycle, manual cancel, pack switch, and coalesced render samples.
 * - Render frames ONLY post a coalesced latest position sample (lock-free atomic slot, NEVER blocks render thread).
 * - Generation-guarded task dispatch prevents fast-completing tasks from leaving stale handles or resurrecting cancelled sessions.
 * - Manual cancel persists across reroutes of the SAME navigation session and resets ONLY on a NEW navigation session.
 * - Deleting an unrelated pack does NOT terminate active warmup.
 * - Real-time dashboard tile requests strictly preempt background warmup.
 */
class OfflineRouteCorridorWarmupCore<T : Any>(
    private val configProvider: () -> OfflineCorridorWarmupConfig = { OfflineCorridorWarmupConfig() },
    private val uptimeProvider: () -> Double = { SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0 },
    private val isPayloadUsable: (T) -> Boolean = { true },
    private val estimateBytes: (T, Int) -> Long = { _, sizePx -> sizePx.toLong() * sizePx.toLong() * 4L },
    private val onEvictPayload: (T) -> Unit = {},
    private val coordinatorExecutor: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "NinebotDash-OfflineWarmupCoord").apply { isDaemon = true }
    },
    private val workerExecutor: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "NinebotDash-OfflineWarmupWorker").apply { isDaemon = true }
    },
    private val tileLoader: (
        pack: LocalMBTilesPack,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ) -> LocalMBTilesRenderResult<T>
) {
    private data class CacheEntry<T : Any>(
        val key: String,
        val packId: String,
        val payload: T,
        val estimatedBytes: Long,
        val insertedAtUptime: Double,
        val sourceZoom: Int,
        val usedZoomFallback: Boolean,
        val partialMissingSubTiles: Int
    )

    private data class ActiveNavSession(
        val navSessionId: Long,
        val routeLabel: String,
        var polylineGcj02: List<NavigationGeoPoint>,
        var pack: LocalMBTilesPack?,
        var styleMode: AndroidDarkMapTileManager.StyleMode,
        var fullScreenCoverage: Boolean,
        var lastWarmAnchorGcj02: NavigationGeoPoint?,
        var manuallyCancelled: Boolean
    )

    private data class RenderPositionSample(
        val gcj02: NavigationGeoPoint,
        val styleMode: AndroidDarkMapTileManager.StyleMode,
        val fullScreenCoverage: Boolean
    )

    private val cacheLock = ReentrantLock()
    private val cache = LinkedHashMap<String, CacheEntry<T>>(64, 0.75f, true)
    private var totalEstimatedBytes: Long = 0L
    private var cacheEpoch: Long = 1L

    private val stateLock = ReentrantLock()
    private var session: ActiveNavSession? = null
    private var nextNavSessionId: Long = 1L
    private var taskGeneration: Long = 0L
    private var runningTaskGeneration: Long? = null
    private var activeWorkerFuture: Future<*>? = null
    private var _status: OfflineCorridorWarmupStatus = OfflineCorridorWarmupStatus()

    private val activeRealtimeRequests = AtomicInteger(0)
    private val pendingRenderSample = AtomicReference<RenderPositionSample?>(null)
    private val renderDrainScheduled = AtomicBoolean(false)

    @Volatile
    var onStatusChange: ((OfflineCorridorWarmupStatus) -> Unit)? = null

    val status: OfflineCorridorWarmupStatus
        get() = stateLock.withLock { _status }

    fun currentCacheEpoch(): Long = cacheLock.withLock { cacheEpoch }

    /**
     * Synchronously bumps [cacheEpoch] and clears cached tiles immediately (before rebinding tile manager),
     * preventing any in-flight real-time tile from an old CRS/pack from polluting the cache after switching.
     */
    fun invalidateCacheSynchronously(): Long = cacheLock.withLock {
        cacheEpoch += 1L
        for (e in cache.values) {
            if (isPayloadUsable(e.payload)) onEvictPayload(e.payload)
        }
        cache.clear()
        totalEstimatedBytes = 0L
        cacheEpoch
    }

    fun beginRealtimeFetch() {
        activeRealtimeRequests.incrementAndGet()
    }

    fun endRealtimeFetch() {
        activeRealtimeRequests.updateAndGet { max(0, it - 1) }
    }

    /** Looks up a warmed tile from LRU/TTL cache without blocking; returns null on miss or expiration. */
    fun lookupCachedTile(
        packId: String,
        coordinateSystem: MBTilesCoordinateSystem = MBTilesCoordinateSystem.WGS84_WEB_MERCATOR,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): LocalMBTilesRenderResult.Hit<T>? {
        val key = makeCacheKey(packId, coordinateSystem, cell, sizePx, styleMode)
        val now = uptimeProvider()
        val ttl = configProvider().ttlSeconds
        return cacheLock.withLock {
            val entry = cache[key] ?: return@withLock null
            if (!isPayloadUsable(entry.payload) || (now - entry.insertedAtUptime) > ttl) {
                cache.remove(key)
                totalEstimatedBytes = max(0L, totalEstimatedBytes - entry.estimatedBytes)
                if (isPayloadUsable(entry.payload)) onEvictPayload(entry.payload)
                return@withLock null
            }
            LocalMBTilesRenderResult.Hit(
                payload = entry.payload,
                sourceZoom = entry.sourceZoom,
                usedZoomFallback = entry.usedZoomFallback,
                partialMissingSubTiles = entry.partialMissingSubTiles
            )
        }
    }

    /**
     * Stores a real-time loaded tile into the same bounded LRU/TTL cache so corridor warmup reuses it.
     * If [expectedCacheEpoch] is provided and no longer matches the current [cacheEpoch] (e.g. CRS or pack switched
     * while the real-time read was in flight), the stale write is rejected and NOT stored.
     */
    fun storeRealtimeTile(
        packId: String,
        coordinateSystem: MBTilesCoordinateSystem = MBTilesCoordinateSystem.WGS84_WEB_MERCATOR,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode,
        hit: LocalMBTilesRenderResult.Hit<T>,
        expectedCacheEpoch: Long? = null
    ): Boolean {
        return insertIntoCache(packId, coordinateSystem, cell, sizePx, styleMode, hit, expectedCacheEpoch)
    }

    /** Starts a brand-new navigation session warmup (resets manual cancel flag). */
    fun startNavigationWarmup(
        routeLabel: String,
        polylineGcj02: List<NavigationGeoPoint>,
        pack: LocalMBTilesPack?,
        currentPositionGcj02: NavigationGeoPoint?,
        styleMode: AndroidDarkMapTileManager.StyleMode,
        fullScreenCoverage: Boolean
    ) {
        coordinatorExecutor.execute {
            val newSessionId = stateLock.withLock {
                val sid = nextNavSessionId++
                session = ActiveNavSession(
                    navSessionId = sid,
                    routeLabel = routeLabel,
                    polylineGcj02 = polylineGcj02,
                    pack = pack,
                    styleMode = styleMode,
                    fullScreenCoverage = fullScreenCoverage,
                    lastWarmAnchorGcj02 = currentPositionGcj02,
                    manuallyCancelled = false
                )
                sid
            }
            dispatchWarmupForCurrentSessionOnCoordinator(
                expectedNavSessionId = newSessionId,
                anchorGcj02 = currentPositionGcj02,
                isIncrementalReroute = false
            )
        }
    }

    /** Reroute within the SAME navigation session: preserves manual cancel flag; otherwise runs incremental delta warmup! */
    fun updateReroute(
        routeLabel: String,
        polylineGcj02: List<NavigationGeoPoint>,
        currentPositionGcj02: NavigationGeoPoint?
    ) {
        coordinatorExecutor.execute {
            val (sid, cancelled) = stateLock.withLock {
                val s = session ?: return@execute
                s.polylineGcj02 = polylineGcj02
                s.lastWarmAnchorGcj02 = currentPositionGcj02
                s.navSessionId to s.manuallyCancelled
            }
            if (cancelled) {
                // Same navigation session was manually cancelled -> NEVER resurrect on reroute!
                return@execute
            }
            dispatchWarmupForCurrentSessionOnCoordinator(
                expectedNavSessionId = sid,
                anchorGcj02 = currentPositionGcj02,
                isIncrementalReroute = true,
                overrideRouteLabel = routeLabel
            )
        }
    }

    /**
     * Lock-free coalesced position submission called from render frames.
     * NEVER blocks render thread and NEVER queues per-frame backlog!
     */
    fun submitRenderPositionSample(
        gcj02: NavigationGeoPoint,
        styleMode: AndroidDarkMapTileManager.StyleMode,
        fullScreenCoverage: Boolean
    ) {
        pendingRenderSample.set(RenderPositionSample(gcj02, styleMode, fullScreenCoverage))
        if (renderDrainScheduled.compareAndSet(false, true)) {
            coordinatorExecutor.execute {
                drainPendingRenderSampleOnCoordinator()
            }
        }
    }

    /** Manual user cancellation for current navigation session (persists across reroutes until next new navigation). */
    fun cancelManualWarmup() {
        coordinatorExecutor.execute {
            var toCancel: Future<*>? = null
            val nextStatus = stateLock.withLock {
                taskGeneration += 1L
                runningTaskGeneration = null
                toCancel = activeWorkerFuture
                activeWorkerFuture = null
                session?.manuallyCancelled = true
                _status = _status.copy(phase = OfflineCorridorWarmupStatus.Phase.CANCELLED)
                _status
            }
            toCancel?.cancel(true)
            onStatusChange?.invoke(nextStatus)
        }
    }

    /** Stops navigation session cleanly and cancels any running warmup. */
    fun stopNavigation() {
        coordinatorExecutor.execute {
            pendingRenderSample.set(null)
            var toCancel: Future<*>? = null
            val nextStatus = stateLock.withLock {
                taskGeneration += 1L
                runningTaskGeneration = null
                toCancel = activeWorkerFuture
                activeWorkerFuture = null
                session = null
                _status = OfflineCorridorWarmupStatus(phase = OfflineCorridorWarmupStatus.Phase.IDLE)
                _status
            }
            toCancel?.cancel(true)
            onStatusChange?.invoke(nextStatus)
        }
    }

    /**
     * Switches provider to LOCAL_MBTILES during an ongoing navigation WITHOUT resetting [ActiveNavSession.manuallyCancelled]!
     * - If an active navigation session already exists, preserves its `manuallyCancelled` flag and only restarts warmup if not cancelled.
     * - If no session exists yet (navigation started while online), creates one cleanly.
     */
    fun onProviderSwitchedToLocal(
        routeLabel: String,
        polylineGcj02: List<NavigationGeoPoint>,
        pack: LocalMBTilesPack?,
        currentPositionGcj02: NavigationGeoPoint?,
        styleMode: AndroidDarkMapTileManager.StyleMode,
        fullScreenCoverage: Boolean
    ) {
        coordinatorExecutor.execute {
            val (sid, anchor, cancelled) = stateLock.withLock {
                val existing = session
                if (existing != null) {
                    existing.polylineGcj02 = polylineGcj02
                    existing.pack = pack
                    existing.styleMode = styleMode
                    existing.fullScreenCoverage = fullScreenCoverage
                    val effAnchor = currentPositionGcj02 ?: existing.lastWarmAnchorGcj02
                    existing.lastWarmAnchorGcj02 = effAnchor
                    if (existing.manuallyCancelled) {
                        _status = _status.copy(phase = OfflineCorridorWarmupStatus.Phase.CANCELLED)
                    }
                    Triple(existing.navSessionId, effAnchor, existing.manuallyCancelled)
                } else {
                    val newSid = nextNavSessionId++
                    session = ActiveNavSession(
                        navSessionId = newSid,
                        routeLabel = routeLabel,
                        polylineGcj02 = polylineGcj02,
                        pack = pack,
                        styleMode = styleMode,
                        fullScreenCoverage = fullScreenCoverage,
                        lastWarmAnchorGcj02 = currentPositionGcj02,
                        manuallyCancelled = false
                    )
                    Triple(newSid, currentPositionGcj02, false)
                }
            }
            if (cancelled) {
                onStatusChange?.invoke(status)
                return@execute
            }
            dispatchWarmupForCurrentSessionOnCoordinator(
                expectedNavSessionId = sid,
                anchorGcj02 = anchor,
                isIncrementalReroute = false,
                overrideRouteLabel = routeLabel
            )
        }
    }

    /**
     * Pauses warmup when switching to an online provider while preserving the active navigation session's
     * [ActiveNavSession.manuallyCancelled] flag so switching back to local within the same navigation does NOT resurrect warmup!
     */
    fun pauseForOnlineProvider() {
        coordinatorExecutor.execute {
            pendingRenderSample.set(null)
            var toCancel: Future<*>? = null
            val nextStatus = stateLock.withLock {
                taskGeneration += 1L
                runningTaskGeneration = null
                toCancel = activeWorkerFuture
                activeWorkerFuture = null
                val preservedPhase = if (session?.manuallyCancelled == true) {
                    OfflineCorridorWarmupStatus.Phase.CANCELLED
                } else {
                    OfflineCorridorWarmupStatus.Phase.IDLE
                }
                _status = OfflineCorridorWarmupStatus(phase = preservedPhase)
                _status
            }
            toCancel?.cancel(true)
            clearCacheOnly()
            onStatusChange?.invoke(nextStatus)
        }
    }

    /** Called when active pack, CRS, or provider switches to local MBTiles: clears stale cache & rebuilds active nav warmup if not manually cancelled. */
    fun onActivePackOrSettingsChanged(newActivePack: LocalMBTilesPack?, currentPositionGcj02: NavigationGeoPoint? = null) {
        coordinatorExecutor.execute {
            clearCacheOnly()
            val (sid, anchor, cancelled) = stateLock.withLock {
                taskGeneration += 1L
                runningTaskGeneration = null
                activeWorkerFuture?.cancel(true)
                activeWorkerFuture = null
                val s = session ?: return@withLock Triple(null, null, true)
                s.pack = newActivePack
                val effAnchor = currentPositionGcj02 ?: s.lastWarmAnchorGcj02
                s.lastWarmAnchorGcj02 = effAnchor
                Triple(s.navSessionId, effAnchor, s.manuallyCancelled)
            }
            if (sid != null && !cancelled) {
                dispatchWarmupForCurrentSessionOnCoordinator(
                    expectedNavSessionId = sid,
                    anchorGcj02 = anchor,
                    isIncrementalReroute = false
                )
            } else if (newActivePack == null && sid != null) {
                updateStatusLockedAndNotify(
                    OfflineCorridorWarmupStatus(phase = OfflineCorridorWarmupStatus.Phase.NO_ACTIVE_PACK)
                )
            }
        }
    }

    /** Deleting an UNRELATED pack must NEVER cancel or disturb the active navigation warmup! */
    fun onPackDeleted(deletedPackId: String, nextActivePack: LocalMBTilesPack?) {
        coordinatorExecutor.execute {
            evictPackFromCache(deletedPackId)
            val affectsCurrent = stateLock.withLock {
                session?.pack?.id == deletedPackId
            }
            if (affectsCurrent) {
                onActivePackOrSettingsChanged(nextActivePack)
            }
        }
    }

    fun clearCacheAndCancelAll() {
        coordinatorExecutor.execute {
            pendingRenderSample.set(null)
            var toCancel: Future<*>? = null
            val nextStatus = stateLock.withLock {
                taskGeneration += 1L
                runningTaskGeneration = null
                toCancel = activeWorkerFuture
                activeWorkerFuture = null
                _status = OfflineCorridorWarmupStatus(phase = OfflineCorridorWarmupStatus.Phase.IDLE)
                _status
            }
            toCancel?.cancel(true)
            clearCacheOnly()
            onStatusChange?.invoke(nextStatus)
        }
    }

    /** Blocks until all currently queued coordinator commands finish (for deterministic unit tests). */
    internal fun flushCoordinatorForTesting() {
        coordinatorExecutor.submit {}.get()
    }

    /** Blocks until the currently active background warmup worker finishes (for deterministic unit tests). */
    internal fun awaitActiveWorkerForTesting() {
        val f = stateLock.withLock { activeWorkerFuture }
        runCatching { f?.get() }
    }

    fun cachedEntryCount(): Int = cacheLock.withLock { cache.size }

    fun estimatedCacheBytes(): Long = cacheLock.withLock { totalEstimatedBytes }

    // --- Coordinator-Serialized Internals ---

    private fun drainPendingRenderSampleOnCoordinator() {
        renderDrainScheduled.set(false)
        val sample = pendingRenderSample.getAndSet(null) ?: return
        val cfg = configProvider()
        val action: Triple<Long, NavigationGeoPoint, Boolean>? = stateLock.withLock {
            val s = session ?: return@withLock null
            if (s.manuallyCancelled || s.pack == null) return@withLock null
            val styleOrSizeChanged = (s.styleMode != sample.styleMode) || (s.fullScreenCoverage != sample.fullScreenCoverage)
            val prevAnchor = s.lastWarmAnchorGcj02
            val movedEnough = prevAnchor == null ||
                GeoCoordMath.haversineMeters(prevAnchor, sample.gcj02) >= cfg.lookaheadAdvanceTriggerMeters
            if (!styleOrSizeChanged && !movedEnough) return@withLock null
            if (runningTaskGeneration != null && !styleOrSizeChanged) {
                // Worker already running for current style/size; avoid thrashing
                return@withLock null
            }
            s.styleMode = sample.styleMode
            s.fullScreenCoverage = sample.fullScreenCoverage
            s.lastWarmAnchorGcj02 = sample.gcj02
            Triple(s.navSessionId, sample.gcj02, !styleOrSizeChanged)
        }
        if (action != null) {
            dispatchWarmupForCurrentSessionOnCoordinator(
                expectedNavSessionId = action.first,
                anchorGcj02 = action.second,
                isIncrementalReroute = action.third
            )
        }
    }

    private fun dispatchWarmupForCurrentSessionOnCoordinator(
        expectedNavSessionId: Long,
        anchorGcj02: NavigationGeoPoint?,
        isIncrementalReroute: Boolean,
        overrideRouteLabel: String? = null
    ) {
        val snapshot = stateLock.withLock {
            val s = session ?: return
            if (s.navSessionId != expectedNavSessionId || s.manuallyCancelled) return
            val p = s.pack
            if (p == null) {
                _status = OfflineCorridorWarmupStatus(
                    phase = OfflineCorridorWarmupStatus.Phase.NO_ACTIVE_PACK,
                    routeLabel = overrideRouteLabel ?: s.routeLabel
                )
                onStatusChange?.invoke(_status)
                return
            }
            taskGeneration += 1L
            val gen = taskGeneration
            val prevFuture = activeWorkerFuture
            runningTaskGeneration = gen
            activeWorkerFuture = null
            val label = overrideRouteLabel ?: s.routeLabel
            Quad(gen, p, s.copy(routeLabel = label), prevFuture)
        }
        snapshot.fourth?.cancel(true)

        val gen = snapshot.first
        val pack = snapshot.second
        val sess = snapshot.third

        val future = workerExecutor.submit {
            runWarmupWorker(
                gen = gen,
                pack = pack,
                routeLabel = sess.routeLabel,
                polylineGcj02 = sess.polylineGcj02,
                anchorGcj02 = anchorGcj02,
                styleMode = sess.styleMode,
                fullScreenCoverage = sess.fullScreenCoverage,
                isIncrementalReroute = isIncrementalReroute
            )
        }
        // Only register handle if this exact generation is STILL the active running generation!
        stateLock.withLock {
            if (taskGeneration == gen && runningTaskGeneration == gen) {
                activeWorkerFuture = future
            }
        }
    }

    private data class Quad<A, B, C, D>(val first: A, val second: B, val third: C, val fourth: D)

    private fun runWarmupWorker(
        gen: Long,
        pack: LocalMBTilesPack,
        routeLabel: String,
        polylineGcj02: List<NavigationGeoPoint>,
        anchorGcj02: NavigationGeoPoint?,
        styleMode: AndroidDarkMapTileManager.StyleMode,
        fullScreenCoverage: Boolean,
        isIncrementalReroute: Boolean
    ) {
        try {
            val cfg = configProvider()
            val windowLimit = OfflineCorridorPlanner.effectiveWindowCellLimit(cfg, fullScreenCoverage)
            val cells = OfflineCorridorPlanner.computeLookaheadCorridorCells(
                polylineGcj02 = polylineGcj02,
                currentPositionGcj02 = anchorGcj02,
                fullScreenCoverage = fullScreenCoverage,
                zoom = OfflineCorridorPlanner.DEFAULT_TILE_ZOOM,
                bufferSteps = cfg.corridorBufferSteps,
                maxCells = windowLimit
            )
            val sizePx = if (fullScreenCoverage) {
                OfflineCorridorPlanner.FULL_SCREEN_TILE_SIZE_PX
            } else {
                OfflineCorridorPlanner.DEFAULT_TILE_SIZE_PX
            }

            if (!isGenerationActive(gen)) return

            var processed = 0
            var warmedHit = 0
            var partial = 0
            var skippedCached = 0
            var missing = 0
            var lastMissing: String? = null

            publishStatusIfActive(
                gen,
                OfflineCorridorWarmupStatus(
                    phase = OfflineCorridorWarmupStatus.Phase.WARMING,
                    packId = pack.id,
                    packName = pack.displayName,
                    routeLabel = routeLabel,
                    totalCorridorCells = cells.size,
                    processedCells = 0,
                    cachedEntryCount = cachedEntryCount(),
                    estimatedCacheBytes = estimatedCacheBytes(),
                    isIncrementalReroute = isIncrementalReroute
                )
            )

            for (cell in cells) {
                if (!isGenerationActive(gen) || Thread.currentThread().isInterrupted) return

                // Real-time dashboard request priority: yield cleanly while live tile is fetching
                var yieldSpins = 0
                while (activeRealtimeRequests.get() > 0 && yieldSpins < 25) {
                    if (!isGenerationActive(gen) || Thread.currentThread().isInterrupted) return
                    try {
                        Thread.sleep(20)
                    } catch (_: InterruptedException) {
                        return
                    }
                    yieldSpins += 1
                }

                val existing = lookupCachedTile(pack.id, pack.coordinateSystem, cell, sizePx, styleMode)
                if (existing != null) {
                    skippedCached += 1
                    processed += 1
                } else {
                    val epochBeforeLoad = currentCacheEpoch()
                    when (val res = tileLoader(pack, cell, sizePx, styleMode)) {
                        is LocalMBTilesRenderResult.Hit -> {
                            if (!isGenerationActive(gen)) {
                                if (isPayloadUsable(res.payload)) onEvictPayload(res.payload)
                                return
                            }
                            insertIntoCache(pack.id, pack.coordinateSystem, cell, sizePx, styleMode, res, expectedCacheEpoch = epochBeforeLoad)
                            if (res.partialMissingSubTiles > 0) {
                                partial += 1
                            } else {
                                warmedHit += 1
                            }
                            processed += 1
                        }
                        is LocalMBTilesRenderResult.Missing -> {
                            missing += 1
                            lastMissing = res.reason
                            processed += 1
                        }
                    }
                }

                publishStatusIfActive(
                    gen,
                    OfflineCorridorWarmupStatus(
                        phase = OfflineCorridorWarmupStatus.Phase.WARMING,
                        packId = pack.id,
                        packName = pack.displayName,
                        routeLabel = routeLabel,
                        totalCorridorCells = cells.size,
                        processedCells = processed,
                        warmedHitCells = warmedHit,
                        partialCoverageCells = partial,
                        skippedAlreadyCachedCells = skippedCached,
                        missingCoverageCells = missing,
                        cachedEntryCount = cachedEntryCount(),
                        estimatedCacheBytes = estimatedCacheBytes(),
                        isIncrementalReroute = isIncrementalReroute,
                        lastMissingReason = lastMissing
                    )
                )
            }

            publishStatusIfActive(
                gen,
                OfflineCorridorWarmupStatus(
                    phase = OfflineCorridorWarmupStatus.Phase.COMPLETED,
                    packId = pack.id,
                    packName = pack.displayName,
                    routeLabel = routeLabel,
                    totalCorridorCells = cells.size,
                    processedCells = processed,
                    warmedHitCells = warmedHit,
                    partialCoverageCells = partial,
                    skippedAlreadyCachedCells = skippedCached,
                    missingCoverageCells = missing,
                    cachedEntryCount = cachedEntryCount(),
                    estimatedCacheBytes = estimatedCacheBytes(),
                    isIncrementalReroute = isIncrementalReroute,
                    lastMissingReason = lastMissing
                )
            )
        } finally {
            stateLock.withLock {
                if (runningTaskGeneration == gen) {
                    runningTaskGeneration = null
                    activeWorkerFuture = null
                }
            }
        }
    }

    private fun isGenerationActive(gen: Long): Boolean = stateLock.withLock {
        taskGeneration == gen && runningTaskGeneration == gen
    }

    private fun publishStatusIfActive(gen: Long, status: OfflineCorridorWarmupStatus) {
        val shouldNotify = stateLock.withLock {
            if (taskGeneration == gen && runningTaskGeneration == gen) {
                _status = status
                true
            } else {
                false
            }
        }
        if (shouldNotify) onStatusChange?.invoke(status)
    }

    private fun updateStatusLockedAndNotify(status: OfflineCorridorWarmupStatus) {
        stateLock.withLock { _status = status }
        onStatusChange?.invoke(status)
    }

    private fun insertIntoCache(
        packId: String,
        coordinateSystem: MBTilesCoordinateSystem,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode,
        hit: LocalMBTilesRenderResult.Hit<T>,
        expectedCacheEpoch: Long? = null
    ): Boolean {
        val key = makeCacheKey(packId, coordinateSystem, cell, sizePx, styleMode)
        val now = uptimeProvider()
        val cfg = configProvider()
        val estBytes = estimateBytes(hit.payload, sizePx)
        return cacheLock.withLock {
            if (expectedCacheEpoch != null && cacheEpoch != expectedCacheEpoch) {
                return@withLock false
            }
            evictExpiredLocked(now, cfg.ttlSeconds)
            val prev = cache.remove(key)
            if (prev != null) {
                totalEstimatedBytes = max(0L, totalEstimatedBytes - prev.estimatedBytes)
                if (prev.payload !== hit.payload && isPayloadUsable(prev.payload)) {
                    onEvictPayload(prev.payload)
                }
            }
            cache[key] = CacheEntry(
                key = key,
                packId = packId,
                payload = hit.payload,
                estimatedBytes = estBytes,
                insertedAtUptime = now,
                sourceZoom = hit.sourceZoom,
                usedZoomFallback = hit.usedZoomFallback,
                partialMissingSubTiles = hit.partialMissingSubTiles
            )
            totalEstimatedBytes += estBytes
            evictToLimitsLocked(cfg)
            true
        }
    }

    private fun evictExpiredLocked(now: Double, ttlSec: Double) {
        val it = cache.entries.iterator()
        while (it.hasNext()) {
            val e = it.next().value
            if ((now - e.insertedAtUptime) > ttlSec || !isPayloadUsable(e.payload)) {
                it.remove()
                totalEstimatedBytes = max(0L, totalEstimatedBytes - e.estimatedBytes)
                if (isPayloadUsable(e.payload)) onEvictPayload(e.payload)
            }
        }
    }

    private fun evictToLimitsLocked(cfg: OfflineCorridorWarmupConfig) {
        val it = cache.entries.iterator()
        while (it.hasNext() && (cache.size > cfg.maxCachedEntries || totalEstimatedBytes > cfg.maxCachedBytes)) {
            val oldest = it.next().value
            it.remove()
            totalEstimatedBytes = max(0L, totalEstimatedBytes - oldest.estimatedBytes)
            if (isPayloadUsable(oldest.payload)) onEvictPayload(oldest.payload)
        }
    }

    private fun clearCacheOnly() {
        cacheLock.withLock {
            cacheEpoch += 1L
            for (e in cache.values) {
                if (isPayloadUsable(e.payload)) onEvictPayload(e.payload)
            }
            cache.clear()
            totalEstimatedBytes = 0L
        }
    }

    private fun evictPackFromCache(packId: String) {
        cacheLock.withLock {
            cacheEpoch += 1L
            val it = cache.entries.iterator()
            while (it.hasNext()) {
                val e = it.next().value
                if (e.packId == packId) {
                    it.remove()
                    totalEstimatedBytes = max(0L, totalEstimatedBytes - e.estimatedBytes)
                    if (isPayloadUsable(e.payload)) onEvictPayload(e.payload)
                }
            }
        }
    }

    companion object {
        fun makeCacheKey(
            packId: String,
            coordinateSystem: MBTilesCoordinateSystem = MBTilesCoordinateSystem.WGS84_WEB_MERCATOR,
            cell: GeoCoordMath.QuantizedTileCell,
            sizePx: Int,
            styleMode: AndroidDarkMapTileManager.StyleMode
        ): String = "$packId|${coordinateSystem.rawValue}|${styleMode.keyPrefix}|$sizePx|${cell.cacheKey}"
    }
}
