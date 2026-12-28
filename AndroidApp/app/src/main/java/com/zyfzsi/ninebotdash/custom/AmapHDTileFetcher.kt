// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticAggregator
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import com.zyfzsi.ninebotdash.nav.AndroidDarkMapTileManager
import java.net.URL
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * Android 底图数据源偏好（高清高德 scale=2 瓦片 / 原版高德静态图 / 本地合法 MBTiles 栅格离线包）
 */
enum class MapTileProviderMode(val rawValue: String, val title: String, val shortTitle: String) {
    AMAP_HD("amapHD", "高清高德瓦片 (2x)", "高清高德 2x"),
    AMAP_STATIC("amapStatic", "高德静态图 (原版)", "高德静态图"),
    LOCAL_MBTILES("localMBTiles", "本地离线地图包 (MBTiles)", "本地 MBTiles");

    companion object {
        fun fromRaw(raw: String?): MapTileProviderMode =
            entries.firstOrNull { it.rawValue == raw } ?: AMAP_HD
    }
}

/**
 * 基于高德 `webrd0{1-4}` `scale=2`（512px 视网膜瓦片）的高清路网底图拼接器。
 * 输出 `sizePx * 2` 高清 Bitmap（中心严格对齐 `QuantizedTileCell.centerWorldPx`），
 * 在不改上游导航坐标公式的前提下提供 2× 清晰度，且免高德静态图配额。
 */
class AmapHDTileFetcher(private val appContext: Context) {

    /** 骑行分享海报底图及 1:1 对齐后的轨迹像素点 */
    data class PosterMapBackdrop(
        val bitmap: Bitmap,
        val widthPx: Int,
        val heightPx: Int,
        val alignedPoints: List<Pair<Float, Float>>
    )

    /** 带真实网络回执与实际传输网络归属的瓦片拉取结果（纯内存缓存命中时 performedRealNetworkRequest 为 false）。 */
    data class AmapHDFetchResult(
        val bitmap: Bitmap?,
        val performedRealNetworkRequest: Boolean,
        val errorCategory: String? = null,
        val networkAttribution: com.zyfzsi.ninebotdash.core.custom.MapRequestNetworkAttribution? = null
    )

    private val cacheLock = Any()
    private val tileCache = LinkedHashMap<String, Bitmap>(64, 0.75f, true)
    private val tileExecutor = Executors.newFixedThreadPool(4) { r ->
        Thread(r, "NinebotDash-AmapHDTile").apply { isDaemon = true }
    }
    private val errorAggregator = CustomDiagnosticAggregator(
        module = CustomDiagModule.NAV_TILE,
        eventName = "amap_tile_fetch_errors",
        level = CustomDiagLevel.WARN,
        windowSec = 30.0
    )

    /**
     * 拉取并拼接覆盖 `cell` 的高清 2x 瓦片图（逻辑覆盖 `sizePx` 个 Web Mercator 像素，输出像素为 `sizePx * 2`）。
     * 严格要求覆盖范围内的所有子瓦片全部成功，任何缺片均返回 null（避免将残图永久缓存为完整命中）。
     */
    fun fetchHDTile(
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): Bitmap? = fetchHDTileWithReceipt(cell, sizePx, styleMode).bitmap

    fun fetchHDTileWithReceipt(
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): AmapHDFetchResult {
        val z = cell.zoom
        val centerX = cell.centerWorldPx.x
        val centerY = cell.centerWorldPx.y
        val halfLogic = sizePx * 0.5
        val minWorldX = centerX - halfLogic
        val maxWorldX = centerX + halfLogic
        val minWorldY = centerY - halfLogic
        val maxWorldY = centerY + halfLogic

        val coords = computeCoveredTileCoords(
            minWorldX = minWorldX,
            maxWorldX = maxWorldX,
            minWorldY = minWorldY,
            maxWorldY = maxWorldY,
            zoom = z
        )
        if (coords.isEmpty()) return AmapHDFetchResult(null, performedRealNetworkRequest = false)

        val didNetwork = java.util.concurrent.atomic.AtomicBoolean(false)
        val lastErr = java.util.concurrent.atomic.AtomicReference<String?>(null)
        val observedAttributions = java.util.Collections.synchronizedList(
            ArrayList<com.zyfzsi.ninebotdash.core.custom.MapRequestNetworkAttribution>()
        )
        val fetched = collectCompleteTilesOrNull(
            coords = coords,
            executor = tileExecutor,
            isUsable = { !it.isRecycled },
            fetchOne = { tx, ty ->
                val res = fetchSingleScale2TileWithReceipt(tx, ty, z, styleMode)
                if (res.performedRealNetworkRequest) {
                    didNetwork.set(true)
                    res.networkAttribution?.let { observedAttributions.add(it) }
                }
                if (res.errorCategory != null) lastErr.compareAndSet(null, res.errorCategory)
                res.bitmap
            }
        )
        val consolidatedAttribution: com.zyfzsi.ninebotdash.core.custom.MapRequestNetworkAttribution? = synchronized(observedAttributions) {
            if (!didNetwork.get() || observedAttributions.isEmpty()) {
                null
            } else {
                val first = observedAttributions.first()
                if (observedAttributions.all { it == first }) {
                    first
                } else {
                    com.zyfzsi.ninebotdash.core.custom.MapRequestNetworkAttribution(
                        com.zyfzsi.ninebotdash.core.custom.MapNetworkTransportKind.UNKNOWN,
                        null
                    )
                }
            }
        }
        if (fetched == null) {
            return AmapHDFetchResult(
                bitmap = null,
                performedRealNetworkRequest = didNetwork.get(),
                errorCategory = lastErr.get() ?: "tile_incomplete",
                networkAttribution = consolidatedAttribution
            )
        }

        val renderScale = 2.0
        val outPx = sizePx * 2
        val outBmp = runCatching {
            Bitmap.createBitmap(outPx, outPx, Bitmap.Config.ARGB_8888)
        }.getOrNull() ?: return AmapHDFetchResult(null, performedRealNetworkRequest = didNetwork.get(), errorCategory = "oom")
        val stitched = try {
            val canvas = Canvas(outBmp)
            if (styleMode == AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT) {
                canvas.drawColor(Color.rgb(9, 13, 20))
            } else {
                canvas.drawColor(Color.rgb(240, 242, 245))
            }

            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            val tileDrawSize = (256.0 * renderScale).toFloat()
            for ((tx, ty, tileBmp) in fetched) {
                if (tileBmp.isRecycled) {
                    if (!outBmp.isRecycled) outBmp.recycle()
                    return AmapHDFetchResult(null, performedRealNetworkRequest = didNetwork.get(), errorCategory = "recycled")
                }
                val worldLeft = tx * 256.0
                val worldTop = ty * 256.0
                val drawX = ((worldLeft - minWorldX) * renderScale).toFloat()
                val drawY = ((worldTop - minWorldY) * renderScale).toFloat()
                val src = Rect(0, 0, tileBmp.width, tileBmp.height)
                val dst = RectF(drawX, drawY, drawX + tileDrawSize, drawY + tileDrawSize)
                canvas.drawBitmap(tileBmp, src, dst, paint)
            }
            outBmp
        } catch (_: Throwable) {
            if (!outBmp.isRecycled) outBmp.recycle()
            null
        }
        return AmapHDFetchResult(
            bitmap = stitched,
            performedRealNetworkRequest = didNetwork.get(),
            errorCategory = if (stitched == null) (lastErr.get() ?: "stitch_failed") else null,
            networkAttribution = consolidatedAttribution
        )
    }

    /**
     * 拉取并拼接骑行分享海报暗色路网底图（基于已脱敏 WGS-84 轨迹包围盒，输出 1:1 道路对齐像素点）。
     * 离线、超长轨迹无法完整覆盖、或任一子瓦片缺失时返回 null，由调用方平滑回退纯色暗底矢量轨迹。
     */
    fun fetchPosterDarkMapBackdrop(
        wgsCoords: List<Pair<Double, Double>>,
        widthPx: Int = 640,
        heightPx: Int = 360
    ): PosterMapBackdrop? {
        val plan = computePosterBackdropPlan(wgsCoords, widthPx, heightPx) ?: return null
        val fetched = collectCompleteTilesOrNull(
            coords = plan.tileCoords,
            executor = tileExecutor,
            isUsable = { !it.isRecycled },
            fetchOne = { tx, ty ->
                fetchSingleScale2Tile(tx, ty, plan.zoom, AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT)
            }
        ) ?: return null

        val outBmp = runCatching {
            Bitmap.createBitmap(plan.widthPx, plan.heightPx, Bitmap.Config.ARGB_8888)
        }.getOrNull() ?: return null
        return try {
            val canvas = Canvas(outBmp)
            canvas.drawColor(Color.rgb(9, 13, 20))
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            val tileDrawSize = (256.0 * plan.renderScale).toFloat()
            for ((tx, ty, tileBmp) in fetched) {
                if (tileBmp.isRecycled) {
                    if (!outBmp.isRecycled) outBmp.recycle()
                    return null
                }
                val drawX = ((tx * 256.0 - plan.minWorldX) * plan.renderScale).toFloat()
                val drawY = ((ty * 256.0 - plan.minWorldY) * plan.renderScale).toFloat()
                val src = Rect(0, 0, tileBmp.width, tileBmp.height)
                val dst = RectF(drawX, drawY, drawX + tileDrawSize, drawY + tileDrawSize)
                canvas.drawBitmap(tileBmp, src, dst, paint)
            }
            PosterMapBackdrop(outBmp, plan.widthPx, plan.heightPx, plan.alignedPoints)
        } catch (_: Throwable) {
            if (!outBmp.isRecycled) outBmp.recycle()
            null
        }
    }

    private fun fetchSingleScale2Tile(
        x: Int,
        y: Int,
        z: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): Bitmap? = fetchSingleScale2TileWithReceipt(x, y, z, styleMode).bitmap

    private fun fetchSingleScale2TileWithReceipt(
        x: Int,
        y: Int,
        z: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): AmapHDFetchResult {
        val key = "${styleMode.keyPrefix}_${z}_${x}_${y}"
        lookupTile(key)?.let { return AmapHDFetchResult(it, performedRealNetworkRequest = false) }

        val shard = ((abs(x) + abs(y)) % 4) + 1
        val url = URL("https://webrd0$shard.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=2&style=8&x=$x&y=$y&z=$z")
        var conn: java.net.HttpURLConnection? = null
        var attr: com.zyfzsi.ninebotdash.core.custom.MapRequestNetworkAttribution? = null
        return try {
            val opened = AndroidDarkMapTileManager.openInternetConnectionWithAttribution(appContext, url)
            attr = opened.attribution
            conn = opened.connection.apply {
                connectTimeout = 6_000
                readTimeout = 8_000
                requestMethod = "GET"
                setRequestProperty("User-Agent", "Mozilla/5.0")
            }
            val code = conn.responseCode
            if (code != 200) {
                val cat = "http_$code"
                errorAggregator.recordError(cat)
                return AmapHDFetchResult(null, performedRealNetworkRequest = true, errorCategory = cat, networkAttribution = attr)
            }
            val bytes = conn.inputStream.use { it.readBytes() }
            if (bytes.isEmpty()) {
                errorAggregator.recordError("empty_body")
                return AmapHDFetchResult(null, performedRealNetworkRequest = true, errorCategory = "empty_body", networkAttribution = attr)
            }
            val opts = BitmapFactory.Options().apply {
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val raw = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) ?: run {
                errorAggregator.recordError("decode_failed")
                return AmapHDFetchResult(null, performedRealNetworkRequest = true, errorCategory = "decode_failed", networkAttribution = attr)
            }
            if (raw.width <= 0 || raw.height <= 0) {
                raw.recycle()
                errorAggregator.recordError("invalid_dim")
                return AmapHDFetchResult(null, performedRealNetworkRequest = true, errorCategory = "invalid_dim", networkAttribution = attr)
            }
            val styled = when (styleMode) {
                AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT -> {
                    val dark = stylizeDarkCockpit(raw)
                    if (dark !== raw) raw.recycle()
                    dark
                }
                AndroidDarkMapTileManager.StyleMode.ORIGINAL_DAYLIGHT -> raw
            }
            storeTile(key, styled)
            errorAggregator.recordSample()
            AmapHDFetchResult(styled, performedRealNetworkRequest = true, errorCategory = null, networkAttribution = attr)
        } catch (t: Throwable) {
            val cat = t.javaClass.simpleName
            errorAggregator.recordError(cat)
            AmapHDFetchResult(null, performedRealNetworkRequest = true, errorCategory = cat, networkAttribution = attr)
        } finally {
            conn?.disconnect()
        }
    }

    private fun lookupTile(key: String): Bitmap? = synchronized(cacheLock) {
        val bmp = tileCache[key] ?: return@synchronized null
        if (bmp.isRecycled) {
            tileCache.remove(key)
            return@synchronized null
        }
        bmp
    }

    private fun storeTile(key: String, bmp: Bitmap) {
        synchronized(cacheLock) {
            tileCache[key] = bmp
            while (tileCache.size > MAX_TILE_CACHE) {
                val eldestKey = tileCache.entries.firstOrNull()?.key ?: break
                tileCache.remove(eldestKey)
            }
        }
    }

    companion object {
        private const val MAX_TILE_CACHE = 64
        internal const val MAX_POSTER_BACKDROP_DIM = 2048
        internal const val MAX_POSTER_BACKDROP_PIXELS = 4_194_304L
        internal const val MAX_POSTER_TILES = 16
        internal const val POSTER_RENDER_SCALE = 2.0
        internal const val POSTER_FIT_FILL_RATIO = 0.78
        internal const val POSTER_MIN_ZOOM = 3
        internal const val POSTER_MAX_ZOOM = 17

        internal data class PosterBackdropPlan(
            val zoom: Int,
            val widthPx: Int,
            val heightPx: Int,
            val renderScale: Double,
            val minWorldX: Double,
            val minWorldY: Double,
            val tileCoords: List<Pair<Int, Int>>,
            val alignedPoints: List<Pair<Float, Float>>
        )

        /**
         * 半开区间 `[minWorldX, maxWorldX) x [minWorldY, maxWorldY)` 的精确瓦片索引覆盖计算。
         * 当 `maxWorldX` / `maxWorldY` 恰好落在 `256.0` 整数倍时，不会多拉画布外的一列/一行瓦片。
         */
        internal fun computeCoveredTileCoords(
            minWorldX: Double,
            maxWorldX: Double,
            minWorldY: Double,
            maxWorldY: Double,
            zoom: Int
        ): List<Pair<Int, Int>> {
            if (zoom < 0 || zoom > 22) return emptyList()
            if (!minWorldX.isFinite() || !maxWorldX.isFinite() || !minWorldY.isFinite() || !maxWorldY.isFinite()) {
                return emptyList()
            }
            if (maxWorldX <= minWorldX || maxWorldY <= minWorldY) return emptyList()

            val maxTileIndex = (1 shl zoom) - 1
            val txMin = max(0, floor(minWorldX / 256.0).toInt())
            val txMax = min(maxTileIndex, ceil(maxWorldX / 256.0).toInt() - 1)
            val tyMin = max(0, floor(minWorldY / 256.0).toInt())
            val tyMax = min(maxTileIndex, ceil(maxWorldY / 256.0).toInt() - 1)
            if (txMin > txMax || tyMin > tyMax) return emptyList()

            val coords = ArrayList<Pair<Int, Int>>((txMax - txMin + 1) * (tyMax - tyMin + 1))
            for (ty in tyMin..tyMax) {
                for (tx in txMin..txMax) {
                    coords.add(tx to ty)
                }
            }
            return coords
        }

        /**
         * 并发拉取所有必需子瓦片；只有全部瓦片均成功且可用时才返回完整列表，否则立即取消其余任务并返回 null。
         */
        internal fun <T : Any> collectCompleteTilesOrNull(
            coords: List<Pair<Int, Int>>,
            executor: ExecutorService,
            isUsable: (T) -> Boolean = { true },
            fetchOne: (Int, Int) -> T?
        ): List<Triple<Int, Int, T>>? {
            if (coords.isEmpty()) return null
            val futures = try {
                coords.map { (tx, ty) ->
                    executor.submit(Callable<Triple<Int, Int, T>?> {
                        if (Thread.currentThread().isInterrupted) return@Callable null
                        val item = fetchOne(tx, ty) ?: return@Callable null
                        if (!isUsable(item)) return@Callable null
                        Triple(tx, ty, item)
                    })
                }
            } catch (_: Throwable) {
                return null
            }

            val fetched = ArrayList<Triple<Int, Int, T>>(coords.size)
            for (f in futures) {
                if (Thread.currentThread().isInterrupted) {
                    futures.forEach { it.cancel(true) }
                    return null
                }
                val item = runCatching { f.get() }.getOrNull()
                if (item == null || !isUsable(item.third)) {
                    futures.forEach { it.cancel(true) }
                    return null
                }
                fetched.add(item)
            }
            return if (fetched.size == coords.size) fetched else null
        }

        /**
         * 纯数学投影计划（无网络/Android 依赖，供单测直接验证 WGS-84 -> GCJ-02 与 2x Web Mercator 1:1 对齐）。
         * 动态向下搜索至 [POSTER_MIN_ZOOM] 以完整覆盖长途骑行轨迹；若即使降到最低缩放级别或受最大瓦片数/世界边界限制
         * 仍无法将整段脱敏轨迹完整放入画布内，返回 null 由调用方回退纯色矢量轨迹（绝不裁切轨迹）。
         */
        internal fun computePosterBackdropPlan(
            wgsCoords: List<Pair<Double, Double>>,
            widthPx: Int = 640,
            heightPx: Int = 360
        ): PosterBackdropPlan? {
            if (wgsCoords.size < 2 || widthPx <= 0 || heightPx <= 0) return null
            if (widthPx > MAX_POSTER_BACKDROP_DIM || heightPx > MAX_POSTER_BACKDROP_DIM) return null
            if (widthPx.toLong() * heightPx.toLong() > MAX_POSTER_BACKDROP_PIXELS) return null
            val gcjPts = wgsCoords.map { (lat, lon) ->
                if (!lat.isFinite() || !lon.isFinite()) return null
                GeoCoordMath.wgs84ToGcj02(NavigationGeoPoint(lat, lon))
            }
            val renderScale = POSTER_RENDER_SCALE
            val logicalW = widthPx / renderScale
            val logicalH = heightPx / renderScale
            val maxFitW = logicalW * POSTER_FIT_FILL_RATIO
            val maxFitH = logicalH * POSTER_FIT_FILL_RATIO

            for (z in POSTER_MAX_ZOOM downTo POSTER_MIN_ZOOM) {
                val worldSize = (1 shl z) * 256.0
                if (logicalW > worldSize || logicalH > worldSize) continue

                val pts = gcjPts.map { GeoCoordMath.latLngToWorldPx(it, z) }
                val loX = pts.minOf { it.x }
                val hiX = pts.maxOf { it.x }
                val loY = pts.minOf { it.y }
                val hiY = pts.maxOf { it.y }
                if ((hiX - loX) > maxFitW || (hiY - loY) > maxFitH) {
                    continue
                }

                val centerX = (loX + hiX) * 0.5
                val centerY = (loY + hiY) * 0.5
                val minWorldX = centerX - logicalW * 0.5
                val maxWorldX = centerX + logicalW * 0.5
                val minWorldY = centerY - logicalH * 0.5
                val maxWorldY = centerY + logicalH * 0.5
                if (minWorldX < 0.0 || maxWorldX > worldSize || minWorldY < 0.0 || maxWorldY > worldSize) {
                    continue
                }

                val tileCoords = computeCoveredTileCoords(
                    minWorldX = minWorldX,
                    maxWorldX = maxWorldX,
                    minWorldY = minWorldY,
                    maxWorldY = maxWorldY,
                    zoom = z
                )
                if (tileCoords.isEmpty() || tileCoords.size > MAX_POSTER_TILES) {
                    continue
                }

                val aligned = pts.map { pt ->
                    ((pt.x - minWorldX) * renderScale).toFloat() to ((pt.y - minWorldY) * renderScale).toFloat()
                }
                val allInCanvas = aligned.all { (px, py) ->
                    px.isFinite() && py.isFinite() && px in 0f..widthPx.toFloat() && py in 0f..heightPx.toFloat()
                }
                if (!allInCanvas) continue

                return PosterBackdropPlan(
                    zoom = z,
                    widthPx = widthPx,
                    heightPx = heightPx,
                    renderScale = renderScale,
                    minWorldX = minWorldX,
                    minWorldY = minWorldY,
                    tileCoords = tileCoords,
                    alignedPoints = aligned
                )
            }
            return null
        }

        @Volatile
        private var sharedPosterFetcher: AmapHDTileFetcher? = null

        fun fetchPosterDarkMapBackdrop(
            context: Context,
            wgsCoords: List<Pair<Double, Double>>,
            widthPx: Int = 640,
            heightPx: Int = 360
        ): PosterMapBackdrop? {
            val fetcher = sharedPosterFetcher ?: synchronized(this) {
                sharedPosterFetcher ?: AmapHDTileFetcher(context.applicationContext).also {
                    sharedPosterFetcher = it
                }
            }
            return fetcher.fetchPosterDarkMapBackdrop(wgsCoords, widthPx, heightPx)
        }

        /**
         * 语义级暗黑路网重着色（与 iOS `AmapHDTileFetcher.stylizeDarkCockpit` 1:1 对齐，主干道/次干道/水体/绿地清晰分层）
         */
        fun stylizeDarkCockpit(image: Bitmap): Bitmap {
            val w = image.width
            val h = image.height
            if (w <= 0 || h <= 0) return image
            val pixels = IntArray(w * h)
            image.getPixels(pixels, 0, w, 0, 0, w, h)

            for (i in pixels.indices) {
                val px = pixels[i]
                val r = (px ushr 16) and 0xFF
                val g = (px ushr 8) and 0xFF
                val b = px and 0xFF
                pixels[i] = stylizeDarkPixel(r, g, b)
            }
            return Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
        }

        internal fun stylizeDarkPixel(r: Int, g: Int, b: Int): Int {
            val maxC = max(r, max(g, b))
            val minC = min(r, min(g, b))
            val sat = maxC - minC
            val lum = (r * 77 + g * 150 + b * 29) ushr 8

            return when {
                b > r + 18 && b > 175 && sat > 18 -> Color.argb(255, 7, 24, 48)
                g > r + 10 && g >= b + 4 && lum > 150 -> Color.argb(255, 10, 30, 26)
                r > b + 28 && g > b + 12 && r > 195 -> Color.argb(255, 58, 92, 128)
                lum >= 246 && sat <= 8 -> Color.argb(255, 36, 54, 80)
                lum >= 218 && sat <= 14 -> Color.argb(255, 22, 34, 52)
                lum < 140 -> Color.argb(255, 74, 94, 116)
                else -> Color.argb(255, 9, 14, 24)
            }
        }
    }
}
