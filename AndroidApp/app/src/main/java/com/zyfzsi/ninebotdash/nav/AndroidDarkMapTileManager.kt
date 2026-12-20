// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.nav

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.SystemClock
import com.zyfzsi.ninebotdash.core.navigation.AmapNavigationException
import com.zyfzsi.ninebotdash.core.navigation.AmapWebServiceClient
import com.zyfzsi.ninebotdash.core.navigation.CyclingNavigationEngine
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Fetches, dark-styles, and LRU-caches quantized 512x512 Amap static map tiles on Android.
 * Resolves a validated internet `Network` (preferring cellular when Wi-Fi is a no-internet dashboard AP)
 * and scopes all async fetches by generation and per-request token so `clearCache()` immediately
 * invalidates in-flight work without leaking concurrency slots.
 */
class AndroidDarkMapTileManager(private val appContext: Context) {

    enum class StyleMode(val keyPrefix: String) {
        DARK_COCKPIT("dark"),
        ORIGINAL_DAYLIGHT("day")
    }

    data class CachedTile(
        val cell: GeoCoordMath.QuantizedTileCell,
        val bitmap: Bitmap,
        val token: Int,
        val tileSizePx: Int = TILE_SIZE_PX,
        val styleMode: StyleMode = StyleMode.DARK_COCKPIT
    )

    internal data class FetchOutcome<T : Any>(
        val payload: T,
        val logicalTileSizePx: Int
    )

    internal data class CachedEntry<T : Any>(
        val cell: GeoCoordMath.QuantizedTileCell,
        val payload: T,
        val token: Int,
        val tileSizePx: Int = TILE_SIZE_PX,
        val styleMode: StyleMode = StyleMode.DARK_COCKPIT
    )

    /**
     * Pure-JVM tile cache, in-flight reservation, retry cooldown, unified HUD projection hold,
     * and proactive neighbor-cell prefetch coordinator.
     * Used directly by [AndroidDarkMapTileManager] with `T = Bitmap` and directly exercised in JVM unit tests.
     */
    internal class DarkMapTileCacheCore<T : Any>(
        private val executor: ExecutorService,
        private val clockSec: () -> Double,
        private val retryCooldownSec: Double = DEFAULT_RETRY_COOLDOWN_SEC,
        private val maxCachedTiles: Int = MAX_CACHED_TILES,
        private val maxConcurrentFetches: Int = MAX_CONCURRENT_FETCHES,
        private val isPayloadUsable: (T) -> Boolean = { true },
        private val fetcher: (GeoCoordMath.QuantizedTileCell, Int, StyleMode, String) -> FetchOutcome<T>?
    ) {
        private class InFlightEntry(
            val requestId: Long,
            val generation: Long,
            var isPrefetch: Boolean,
            var future: Future<*>? = null
        )

        private data class PendingSubmission(
            val key: String,
            val cell: GeoCoordMath.QuantizedTileCell,
            val sizePx: Int,
            val styleMode: StyleMode,
            val apiKey: String,
            val generation: Long,
            val requestId: Long,
            val isPrefetch: Boolean
        )

        private val lock = Any()
        private val cache = LinkedHashMap<String, CachedEntry<T>>(32, 0.75f, true)
        private val inFlight = HashMap<String, InFlightEntry>()
        private val failedCooldownUntil = HashMap<String, Double>()
        private var nextToken = 1
        private var nextRequestId = 1L
        private var generation = 1L
        private var lastApiKeyHash = 0
        private var activeTile: CachedEntry<T>? = null
        private var activeTileKey: String? = null

        var onLog: ((String) -> Unit)? = null

        fun inFlightCount(): Int = synchronized(lock) { inFlight.size }

        fun cachedCount(): Int = synchronized(lock) { cache.size }

        fun clearCache() {
            val toCancel = synchronized(lock) {
                generation++
                val futures = inFlight.values.mapNotNull { it.future }
                inFlight.clear()
                cache.clear()
                failedCooldownUntil.clear()
                activeTile = null
                activeTileKey = null
                futures
            }
            toCancel.forEach { it.cancel(true) }
        }

        fun resolveTile(
            gcjPoint: NavigationGeoPoint,
            cleanKey: String,
            uptimeSec: Double,
            styleMode: StyleMode = StyleMode.DARK_COCKPIT,
            fullScreenCoverage: Boolean = false,
            effectiveScale: Double = CyclingNavigationEngine.MIN_TILE_BACKDROP_EFFECTIVE_SCALE
        ): CachedEntry<T>? {
            val reqSizePx = if (fullScreenCoverage) FULL_SCREEN_TILE_SIZE_PX else TILE_SIZE_PX
            val reqGridStep = if (fullScreenCoverage) FULL_SCREEN_GRID_STEP_PX else GRID_STEP_PX
            val targetCell = GeoCoordMath.quantizedTileCell(gcjPoint, TILE_ZOOM, reqGridStep)
            val key = makeCacheKey(targetCell, reqSizePx, styleMode, fullScreenCoverage)
            val keyHash = cleanKey.hashCode()
            val holdReachPx = computeHoldReachPx(reqSizePx, effectiveScale)
            val prefetchCells = computeApproachingPrefetchCells(gcjPoint, targetCell, reqGridStep)

            val submissions = ArrayList<PendingSubmission>(maxConcurrentFetches)
            var cancelledOld: List<Future<*>> = emptyList()
            val result: CachedEntry<T>? = synchronized(lock) {
                if (lastApiKeyHash != 0 && lastApiKeyHash != keyHash) {
                    generation++
                    cancelledOld = inFlight.values.mapNotNull { it.future }
                    inFlight.clear()
                    cache.clear()
                    failedCooldownUntil.clear()
                    activeTile = null
                    activeTileKey = null
                }
                lastApiKeyHash = keyHash

                val rawHit = cache[key]
                val hit = if (rawHit != null && isPayloadUsable(rawHit.payload)) {
                    rawHit
                } else {
                    if (rawHit != null) {
                        cache.remove(key)
                        if (activeTileKey == key) {
                            activeTile = null
                            activeTileKey = null
                        }
                    }
                    null
                }

                val resolved: CachedEntry<T>? = if (hit != null) {
                    activeTile = hit
                    activeTileKey = key
                    hit
                } else {
                    reserveIfEligibleLocked(
                        key = key,
                        cell = targetCell,
                        reqSizePx = reqSizePx,
                        styleMode = styleMode,
                        cleanKey = cleanKey,
                        uptimeSec = uptimeSec,
                        isPrefetch = false,
                        outSubmissions = submissions
                    )
                    val prev = activeTile
                    if (prev != null && isPayloadUsable(prev.payload) && canHoldPreviousTile(
                            prevStyleMode = prev.styleMode,
                            reqStyleMode = styleMode,
                            prevTileSizePx = prev.tileSizePx,
                            reqSizePx = reqSizePx,
                            prevCell = prev.cell,
                            gcjPoint = gcjPoint,
                            holdReachPx = holdReachPx
                        )
                    ) {
                        prev
                    } else {
                        null
                    }
                }

                // Proactively prefetch approaching neighbor cell(s) before reaching HUD projection boundary,
                // always reserving at least 1 concurrency slot for foreground/primary requests.
                val maxPrefetchSlots = max(0, min(MAX_PREFETCH_CONCURRENT, maxConcurrentFetches - 1))
                for (pCell in prefetchCells) {
                    if (inFlight.size >= maxConcurrentFetches - 1 || activePrefetchCountLocked() >= maxPrefetchSlots) break
                    val pKey = makeCacheKey(pCell, reqSizePx, styleMode, fullScreenCoverage)
                    val pCached = cache[pKey]
                    if (pCached != null && isPayloadUsable(pCached.payload)) continue
                    if (pCached != null) cache.remove(pKey)
                    reserveIfEligibleLocked(
                        key = pKey,
                        cell = pCell,
                        reqSizePx = reqSizePx,
                        styleMode = styleMode,
                        cleanKey = cleanKey,
                        uptimeSec = uptimeSec,
                        isPrefetch = true,
                        outSubmissions = submissions
                    )
                }

                resolved
            }

            cancelledOld.forEach { it.cancel(true) }

            for (sub in submissions) {
                submitReservedTask(sub)
            }
            return result
        }

        private fun activePrefetchCountLocked(): Int = inFlight.values.count { it.isPrefetch }

        private fun reserveIfEligibleLocked(
            key: String,
            cell: GeoCoordMath.QuantizedTileCell,
            reqSizePx: Int,
            styleMode: StyleMode,
            cleanKey: String,
            uptimeSec: Double,
            isPrefetch: Boolean,
            outSubmissions: MutableList<PendingSubmission>
        ) {
            val existing = inFlight[key]
            if (existing != null) {
                // Promote an in-flight prefetch to primary when the rider enters that cell,
                // avoiding duplicate fetches while ensuring completion updates activeTile.
                if (!isPrefetch && existing.isPrefetch) {
                    existing.isPrefetch = false
                }
                return
            }
            val cooldown = failedCooldownUntil[key] ?: 0.0
            val slotLimit = if (isPrefetch) max(0, maxConcurrentFetches - 1) else maxConcurrentFetches
            if (inFlight.size >= slotLimit || uptimeSec < cooldown) {
                return
            }
            val requestId = nextRequestId++
            val gen = generation
            inFlight[key] = InFlightEntry(
                requestId = requestId,
                generation = gen,
                isPrefetch = isPrefetch
            )
            outSubmissions.add(
                PendingSubmission(
                    key = key,
                    cell = cell,
                    sizePx = reqSizePx,
                    styleMode = styleMode,
                    apiKey = cleanKey,
                    generation = gen,
                    requestId = requestId,
                    isPrefetch = isPrefetch
                )
            )
        }

        private fun submitReservedTask(sub: PendingSubmission) {
            val future = try {
                executor.submit { executeFetch(sub) }
            } catch (t: Throwable) {
                synchronized(lock) {
                    releaseReservationLocked(sub.key, sub.requestId)
                }
                onLog?.invoke("暗黑街道底图任务提交失败（cell=${sub.key}, err=${t.javaClass.simpleName}）")
                return
            }

            val shouldCancel = synchronized(lock) {
                val entry = inFlight[sub.key]
                if (entry == null || entry.requestId != sub.requestId || generation != sub.generation) {
                    true
                } else {
                    entry.future = future
                    false
                }
            }
            if (shouldCancel) {
                future.cancel(true)
            }
        }

        private fun executeFetch(sub: PendingSubmission) {
            try {
                if (Thread.currentThread().isInterrupted) {
                    synchronized(lock) { releaseReservationLocked(sub.key, sub.requestId) }
                    return
                }
                val outcome = fetcher(sub.cell, sub.sizePx, sub.styleMode, sub.apiKey)
                if (Thread.currentThread().isInterrupted) {
                    synchronized(lock) { releaseReservationLocked(sub.key, sub.requestId) }
                    return
                }
                if (outcome == null || !isPayloadUsable(outcome.payload)) {
                    throw AmapNavigationException("INCOMPLETE_TILE", "地图瓦片不完整或拉取失败")
                }

                synchronized(lock) {
                    val currentEntry = inFlight[sub.key]
                    val promotedToPrimary = if (currentEntry != null && currentEntry.requestId == sub.requestId) {
                        !currentEntry.isPrefetch
                    } else {
                        !sub.isPrefetch
                    }
                    releaseReservationLocked(sub.key, sub.requestId)
                    if (generation != sub.generation) return
                    failedCooldownUntil.remove(sub.key)
                    val tok = nextToken++
                    val entry = CachedEntry(
                        cell = sub.cell,
                        payload = outcome.payload,
                        token = tok,
                        tileSizePx = outcome.logicalTileSizePx,
                        styleMode = sub.styleMode
                    )
                    cache[sub.key] = entry
                    evictOldestCacheEntriesLocked()
                    if (promotedToPrimary) {
                        activeTile = entry
                        activeTileKey = sub.key
                    }
                }
            } catch (t: Throwable) {
                if (t is InterruptedException || Thread.currentThread().isInterrupted) {
                    synchronized(lock) { releaseReservationLocked(sub.key, sub.requestId) }
                    return
                }
                val nowSec = clockSec()
                val shouldLog = synchronized(lock) {
                    releaseReservationLocked(sub.key, sub.requestId)
                    if (generation != sub.generation) return@synchronized false
                    failedCooldownUntil[sub.key] = nowSec + retryCooldownSec
                    trimFailedCooldownsLocked(nowSec)
                    true
                }
                if (shouldLog) {
                    val category = (t as? AmapNavigationException)?.diagnosticCategory ?: "tile_error"
                    onLog?.invoke("暗黑街道底图加载降级（cell=${sub.key}, code=$category）")
                }
            }
        }

        private fun releaseReservationLocked(key: String, requestId: Long) {
            val cur = inFlight[key]
            if (cur != null && cur.requestId == requestId) {
                inFlight.remove(key)
            }
        }

        private fun evictOldestCacheEntriesLocked() {
            while (cache.size > maxCachedTiles) {
                val victimKey = cache.keys.firstOrNull { it != activeTileKey } ?: cache.keys.firstOrNull() ?: break
                cache.remove(victimKey)
            }
        }

        private fun trimFailedCooldownsLocked(nowSec: Double) {
            if (failedCooldownUntil.size <= MAX_FAILED_CELLS) return
            val iter = failedCooldownUntil.entries.iterator()
            while (iter.hasNext()) {
                if (iter.next().value <= nowSec) iter.remove()
            }
            while (failedCooldownUntil.size > MAX_FAILED_CELLS) {
                val earliest = failedCooldownUntil.minByOrNull { it.value }?.key ?: break
                failedCooldownUntil.remove(earliest)
            }
        }
    }

    companion object {
        const val TILE_ZOOM = 16
        const val TILE_SIZE_PX = 512
        const val FULL_SCREEN_TILE_SIZE_PX = 1024
        const val GRID_STEP_PX = 128.0
        const val FULL_SCREEN_GRID_STEP_PX = 192.0
        internal const val MAX_CACHED_TILES = 24
        internal const val MAX_FAILED_CELLS = 64
        internal const val MAX_CONCURRENT_FETCHES = 2
        internal const val MAX_PREFETCH_CONCURRENT = 1
        internal const val DEFAULT_RETRY_COOLDOWN_SEC = 10.0
        internal const val PREFETCH_TRIGGER_RATIO = 0.28

        internal fun makeCacheKey(
            cell: GeoCoordMath.QuantizedTileCell,
            reqSizePx: Int,
            styleMode: StyleMode,
            fullScreenCoverage: Boolean
        ): String = if (styleMode == StyleMode.DARK_COCKPIT && !fullScreenCoverage) {
            cell.cacheKey
        } else {
            "${styleMode.keyPrefix}_${reqSizePx}_${cell.cacheKey}"
        }

        internal fun canResolveTiles(
            apiKey: String,
            allowKeylessCustomTile: Boolean,
            hasCustomTileFetcher: Boolean
        ): Boolean {
            val cleanKey = AmapWebServiceClient.normalizedKey(apiKey)
            return cleanKey.isNotEmpty() || (allowKeylessCustomTile && hasCustomTileFetcher)
        }

        internal fun resolveCachedTileSizePx(
            fromCustomFetcher: Boolean,
            requestedSizePx: Int,
            bitmapWidth: Int,
            bitmapHeight: Int
        ): Int {
            return if (fromCustomFetcher) {
                requestedSizePx
            } else if (bitmapWidth == bitmapHeight && bitmapWidth >= 256) {
                bitmapWidth
            } else {
                requestedSizePx
            }
        }

        /**
         * Unified hold reach directly matching [CyclingNavigationEngine.maxTileBackdropOffsetPx]
         * so held cached tiles are always guaranteed valid for HUD projection (zero cross-grid flash-white).
         */
        internal fun computeHoldReachPx(reqSizePx: Int, effectiveScale: Double): Double {
            return CyclingNavigationEngine.maxTileBackdropOffsetPx(reqSizePx, effectiveScale)
        }

        internal fun canHoldPreviousTile(
            prevStyleMode: StyleMode,
            reqStyleMode: StyleMode,
            prevTileSizePx: Int,
            reqSizePx: Int,
            prevCell: GeoCoordMath.QuantizedTileCell,
            gcjPoint: NavigationGeoPoint,
            holdReachPx: Double
        ): Boolean {
            if (prevStyleMode != reqStyleMode || prevTileSizePx != reqSizePx) return false
            val riderWorld = GeoCoordMath.latLngToWorldPx(gcjPoint, prevCell.zoom)
            val dx = abs(riderWorld.x - prevCell.centerWorldPx.x)
            val dy = abs(riderWorld.y - prevCell.centerWorldPx.y)
            return dx <= holdReachPx && dy <= holdReachPx
        }

        /**
         * Returns ordered adjacent grid cell(s) the rider is approaching once displacement from
         * [currentCell] center exceeds `gridStepPx * PREFETCH_TRIGGER_RATIO`, enabling seamless
         * cross-grid transitions before reaching HUD projection limits.
         */
        internal fun computeApproachingPrefetchCells(
            gcjPoint: NavigationGeoPoint,
            currentCell: GeoCoordMath.QuantizedTileCell,
            gridStepPx: Double
        ): List<GeoCoordMath.QuantizedTileCell> {
            if (!gridStepPx.isFinite() || gridStepPx <= 0.0) return emptyList()
            val riderWorld = GeoCoordMath.latLngToWorldPx(gcjPoint, currentCell.zoom)
            val dx = riderWorld.x - currentCell.centerWorldPx.x
            val dy = riderWorld.y - currentCell.centerWorldPx.y
            val threshold = gridStepPx * PREFETCH_TRIGGER_RATIO
            val stepX = if (abs(dx) >= threshold) if (dx > 0.0) 1 else -1 else 0
            val stepY = if (abs(dy) >= threshold) if (dy > 0.0) 1 else -1 else 0
            if (stepX == 0 && stepY == 0) return emptyList()

            val offsets = ArrayList<Pair<Int, Int>>(3)
            if (stepX != 0 && stepY != 0) {
                offsets.add(stepX to stepY)
                if (abs(dx) >= abs(dy)) {
                    offsets.add(stepX to 0)
                    offsets.add(0 to stepY)
                } else {
                    offsets.add(0 to stepY)
                    offsets.add(stepX to 0)
                }
            } else if (stepX != 0) {
                offsets.add(stepX to 0)
            } else {
                offsets.add(0 to stepY)
            }

            val worldMax = (1 shl currentCell.zoom) * 256.0
            val result = ArrayList<GeoCoordMath.QuantizedTileCell>(offsets.size)
            val seen = HashSet<String>(4).apply { add(currentCell.cacheKey) }
            for ((ox, oy) in offsets) {
                val nx = currentCell.centerWorldPx.x + ox * gridStepPx
                val ny = currentCell.centerWorldPx.y + oy * gridStepPx
                if (nx <= 0.0 || nx >= worldMax || ny <= 0.0 || ny >= worldMax) continue
                val nPoint = GeoCoordMath.worldPxToLatLng(GeoCoordMath.MercatorPixel(nx, ny), currentCell.zoom)
                val nCell = GeoCoordMath.quantizedTileCell(nPoint, currentCell.zoom, gridStepPx)
                if (seen.add(nCell.cacheKey)) {
                    result.add(nCell)
                }
            }
            return result
        }

        /** Finds a validated internet network so HTTPS map/route requests still succeed while on a no-internet dashboard AP. */
        fun openInternetConnection(context: Context, url: URL): HttpURLConnection {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null) {
                val chosen: Network? = runCatching {
                    @Suppress("DEPRECATION")
                    val nets = cm.allNetworks
                    var cellularFallback: Network? = null
                    var validatedWifi: Network? = null
                    for (net in nets) {
                        val caps = cm.getNetworkCapabilities(net) ?: continue
                        val hasNet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                        if (!hasNet) continue
                        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                            cellularFallback = net
                        } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                            validatedWifi = net
                        }
                    }
                    validatedWifi ?: cellularFallback ?: cm.activeNetwork
                }.getOrNull()
                if (chosen != null) {
                    val conn = runCatching { chosen.openConnection(url) as? HttpURLConnection }.getOrNull()
                    if (conn != null) return conn
                }
            }
            return url.openConnection() as HttpURLConnection
        }

        /** Decodes Amap's original daylight static map PNG into an uncompressed ARGB_8888 Bitmap. */
        fun decodeOriginalDaylight(bytes: ByteArray): Bitmap? {
            val opts = BitmapFactory.Options().apply {
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) ?: return null
            if (bmp.width <= 0 || bmp.height <= 0) {
                bmp.recycle()
                return null
            }
            return bmp
        }

        /** Deterministic daylight-to-dark-cockpit pixel transform matching iOS `DarkMapTileProcessor`. */
        fun decodeAndDarkStyle(bytes: ByteArray): Bitmap? {
            val opts = BitmapFactory.Options().apply {
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val raw = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) ?: return null
            val w = raw.width
            val h = raw.height
            if (w <= 0 || h <= 0) {
                raw.recycle()
                return null
            }
            val pixels = IntArray(w * h)
            raw.getPixels(pixels, 0, w, 0, 0, w, h)
            raw.recycle()

            for (i in pixels.indices) {
                val px = pixels[i]
                val r = (px ushr 16) and 0xFF
                val g = (px ushr 8) and 0xFF
                val b = px and 0xFF
                pixels[i] = transformDaylightMapPixel(r, g, b)
            }
            return Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
        }

        fun transformDaylightMapPixel(r: Int, g: Int, b: Int): Int {
            val maxC = max(r, max(g, b))
            val minC = min(r, min(g, b))
            val sat = maxC - minC
            val lum = (r * 77 + g * 150 + b * 29) ushr 8

            if (b > r + 18 && b > 175 && sat > 18) {
                return Color.argb(255, 7, 24, 48)
            }
            if (g > r + 10 && g >= b + 4 && lum > 150) {
                return Color.argb(255, 10, 30, 26)
            }
            if (r > b + 28 && g > b + 12 && r > 200) {
                return Color.argb(255, 54, 84, 118)
            }
            if (lum >= 249 && sat <= 6) {
                return Color.argb(255, 34, 50, 74)
            }
            if (lum >= 224 && sat <= 18) {
                return Color.argb(255, 9, 14, 24)
            }
            if (lum >= 186) {
                val k = max(0, min(255, 245 - lum))
                val cr = min(255, 16 + (k * 3) / 5)
                val cg = min(255, 24 + (k * 4) / 5)
                val cb = min(255, 38 + k)
                return Color.argb(255, cr, cg, cb)
            }
            val inv = max(0, min(255, 215 - lum))
            val cr = min(130, 28 + inv / 3)
            val cg = min(168, 44 + (inv * 2) / 5)
            val cb = min(204, 64 + inv / 2)
            return Color.argb(255, cr, cg, cb)
        }
    }

    private val client = AmapWebServiceClient(
        timeoutMs = 10_000,
        connectionOpener = { url -> openInternetConnection(appContext, url) }
    )
    private val executor = Executors.newFixedThreadPool(MAX_CONCURRENT_FETCHES) { r ->
        Thread(r, "NinebotDash-MapTiles").apply { isDaemon = true }
    }
    private val core = DarkMapTileCacheCore<Bitmap>(
        executor = executor,
        clockSec = { SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0 },
        isPayloadUsable = { !it.isRecycled },
        fetcher = { cell, sizePx, styleMode, apiKey -> fetchBitmapOutcome(cell, sizePx, styleMode, apiKey) }
    )

    var onLog: ((String) -> Unit)? = null
        set(value) {
            field = value
            core.onLog = value
        }
    @Volatile
    var customTileFetcher: ((GeoCoordMath.QuantizedTileCell, Int, StyleMode) -> Bitmap?)? = null
    @Volatile
    var allowKeylessCustomTile: Boolean = false

    fun clearCache() {
        core.clearCache()
    }

    fun canResolveTiles(apiKey: String): Boolean {
        return canResolveTiles(apiKey, allowKeylessCustomTile, customTileFetcher != null)
    }

    fun resolveTile(
        gcjPoint: NavigationGeoPoint,
        apiKey: String,
        enabled: Boolean,
        uptimeSec: Double,
        styleMode: StyleMode = StyleMode.DARK_COCKPIT,
        fullScreenCoverage: Boolean = false,
        effectiveScale: Double = CyclingNavigationEngine.MIN_TILE_BACKDROP_EFFECTIVE_SCALE
    ): CachedTile? {
        if (!enabled || !canResolveTiles(apiKey)) return null
        val cleanKey = AmapWebServiceClient.normalizedKey(apiKey)
        val entry = core.resolveTile(
            gcjPoint = gcjPoint,
            cleanKey = cleanKey,
            uptimeSec = uptimeSec,
            styleMode = styleMode,
            fullScreenCoverage = fullScreenCoverage,
            effectiveScale = effectiveScale
        ) ?: return null
        return CachedTile(
            cell = entry.cell,
            bitmap = entry.payload,
            token = entry.token,
            tileSizePx = entry.tileSizePx,
            styleMode = entry.styleMode
        )
    }

    private fun fetchBitmapOutcome(
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: StyleMode,
        apiKey: String
    ): FetchOutcome<Bitmap>? {
        val customBmp = customTileFetcher?.invoke(cell, sizePx, styleMode)
        if (Thread.currentThread().isInterrupted) return null
        val fromCustomFetcher = customBmp != null && !customBmp.isRecycled
        val bmp = if (fromCustomFetcher) {
            customBmp!!
        } else {
            if (apiKey.isEmpty()) {
                throw AmapNavigationException("NO_API_KEY", "未配置高德 Key 且高清瓦片拉取失败")
            }
            val bytes = client.fetchStaticMapBytes(apiKey, cell.center, cell.zoom, sizePx)
            if (Thread.currentThread().isInterrupted) return null
            when (styleMode) {
                StyleMode.DARK_COCKPIT -> decodeAndDarkStyle(bytes)
                StyleMode.ORIGINAL_DAYLIGHT -> decodeOriginalDaylight(bytes)
            } ?: throw AmapNavigationException("DECODE_ERROR", "地图服务返回格式异常，请稍后重试")
        }
        val actualTilePx = resolveCachedTileSizePx(
            fromCustomFetcher = fromCustomFetcher,
            requestedSizePx = sizePx,
            bitmapWidth = bmp.width,
            bitmapHeight = bmp.height
        )
        return FetchOutcome(payload = bmp, logicalTileSizePx = actualTilePx)
    }
}
