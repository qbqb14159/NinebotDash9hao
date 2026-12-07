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
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.nav.AndroidDarkMapTileManager
import java.net.URL
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * Android 底图数据源偏好（高清高德 scale=2 瓦片 / 原版高德静态图）
 */
enum class MapTileProviderMode(val rawValue: String, val title: String, val shortTitle: String) {
    AMAP_HD("amapHD", "高清高德瓦片 (2x)", "高清高德 2x"),
    AMAP_STATIC("amapStatic", "高德静态图 (原版)", "高德静态图");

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

    private val cacheLock = Any()
    private val tileCache = LinkedHashMap<String, Bitmap>(64, 0.75f, true)
    private val tileExecutor = Executors.newFixedThreadPool(4) { r ->
        Thread(r, "NinebotDash-AmapHDTile").apply { isDaemon = true }
    }

    /**
     * 拉取并拼接覆盖 `cell` 的高清 2x 瓦片图（逻辑覆盖 `sizePx` 个 Web Mercator 像素，输出像素为 `sizePx * 2`）。
     */
    fun fetchHDTile(
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): Bitmap? {
        val z = cell.zoom
        val centerX = cell.centerWorldPx.x
        val centerY = cell.centerWorldPx.y
        val halfLogic = sizePx * 0.5
        val minWorldX = centerX - halfLogic
        val maxWorldX = centerX + halfLogic
        val minWorldY = centerY - halfLogic
        val maxWorldY = centerY + halfLogic

        val maxTileIndex = (1 shl z) - 1
        val txMin = max(0, floor(minWorldX / 256.0).toInt())
        val txMax = min(maxTileIndex, floor(maxWorldX / 256.0).toInt())
        val tyMin = max(0, floor(minWorldY / 256.0).toInt())
        val tyMax = min(maxTileIndex, floor(maxWorldY / 256.0).toInt())
        if (txMin > txMax || tyMin > tyMax) return null

        val coords = ArrayList<Pair<Int, Int>>()
        for (ty in tyMin..tyMax) {
            for (tx in txMin..txMax) {
                coords.add(tx to ty)
            }
        }

        val futures = coords.map { (tx, ty) ->
            tileExecutor.submit(Callable<Triple<Int, Int, Bitmap>?> {
                if (Thread.currentThread().isInterrupted) return@Callable null
                val bmp = fetchSingleScale2Tile(tx, ty, z, styleMode) ?: return@Callable null
                Triple(tx, ty, bmp)
            })
        }

        val fetched = ArrayList<Triple<Int, Int, Bitmap>>(coords.size)
        for (f in futures) {
            if (Thread.currentThread().isInterrupted) {
                futures.forEach { it.cancel(true) }
                return null
            }
            val item = runCatching { f.get() }.getOrNull()
            if (item != null) fetched.add(item)
        }
        if (fetched.isEmpty()) return null

        val renderScale = 2.0
        val outPx = sizePx * 2
        val outBmp = Bitmap.createBitmap(outPx, outPx, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(outBmp)
        if (styleMode == AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT) {
            canvas.drawColor(Color.rgb(9, 13, 20))
        } else {
            canvas.drawColor(Color.rgb(240, 242, 245))
        }

        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        val tileDrawSize = (256.0 * renderScale).toFloat()
        for ((tx, ty, tileBmp) in fetched) {
            if (tileBmp.isRecycled) continue
            val worldLeft = tx * 256.0
            val worldTop = ty * 256.0
            val drawX = ((worldLeft - minWorldX) * renderScale).toFloat()
            val drawY = ((worldTop - minWorldY) * renderScale).toFloat()
            val src = Rect(0, 0, tileBmp.width, tileBmp.height)
            val dst = RectF(drawX, drawY, drawX + tileDrawSize, drawY + tileDrawSize)
            canvas.drawBitmap(tileBmp, src, dst, paint)
        }
        return outBmp
    }

    private fun fetchSingleScale2Tile(
        x: Int,
        y: Int,
        z: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): Bitmap? {
        val key = "${styleMode.keyPrefix}_${z}_${x}_${y}"
        lookupTile(key)?.let { return it }

        val shard = ((abs(x) + abs(y)) % 4) + 1
        val url = URL("https://webrd0$shard.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=2&style=8&x=$x&y=$y&z=$z")
        var conn: java.net.HttpURLConnection? = null
        return try {
            conn = AndroidDarkMapTileManager.openInternetConnection(appContext, url).apply {
                connectTimeout = 6_000
                readTimeout = 8_000
                requestMethod = "GET"
                setRequestProperty("User-Agent", "Mozilla/5.0")
            }
            if (conn.responseCode != 200) return null
            val bytes = conn.inputStream.use { it.readBytes() }
            if (bytes.isEmpty()) return null
            val opts = BitmapFactory.Options().apply {
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val raw = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) ?: return null
            if (raw.width <= 0 || raw.height <= 0) {
                raw.recycle()
                return null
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
            styled
        } catch (_: Throwable) {
            null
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
