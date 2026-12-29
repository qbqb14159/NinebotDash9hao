// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.ui.custom

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import androidx.core.content.FileProvider
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrip
import com.zyfzsi.ninebotdash.core.custom.RideSharePrivacyHelper
import com.zyfzsi.ninebotdash.custom.AmapHDTileFetcher
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal enum class PosterRenderMode {
    MAP_BACKDROP,
    VECTOR_FALLBACK,
    ROUTE_HIDDEN_PRIVACY
}

/**
 * Monotonic request guard for poster basemap fetches.
 * Ensures toggling privacy masking or basemap display immediately invalidates in-flight fetches
 * so stale responses never overwrite newer UI state.
 */
internal class PosterBackdropRequestGuard {
    private var generation: Long = 0L

    fun beginRequest(showMapBackdrop: Boolean, coordsCount: Int): Long? {
        generation += 1L
        if (!showMapBackdrop || coordsCount < 2) {
            return null
        }
        return generation
    }

    fun invalidate() {
        generation += 1L
    }

    fun isCurrent(requestId: Long, showMapBackdrop: Boolean, coordsCount: Int): Boolean {
        return requestId == generation && showMapBackdrop && coordsCount >= 2
    }
}

internal object RideV3SharePosterRenderer {
    suspend fun <T : Any> loadBackdrop(fetch: (Int, Int) -> T?): T? {
        fetch(960, 540)?.let { return it }
        kotlinx.coroutines.yield()
        return fetch(640, 360)
    }

    const val DEFAULT_POSTER_WIDTH_PX = 1080
    const val DEFAULT_POSTER_HEIGHT_PX = 1440
    private const val MAX_CACHED_POSTER_FILES = 3
    private const val POSTER_FILE_PREFIX = "NinebotDash-Poster-"

    fun areAlignedPointsWithinCanvas(
        widthPx: Int,
        heightPx: Int,
        alignedPoints: List<Pair<Float, Float>>
    ): Boolean {
        if (widthPx <= 0 || heightPx <= 0 || alignedPoints.size < 2) return false
        val maxW = widthPx.toFloat()
        val maxH = heightPx.toFloat()
        return alignedPoints.all { (x, y) ->
            x.isFinite() && y.isFinite() && x in 0f..maxW && y in 0f..maxH
        }
    }

    fun isBackdropFullyCoveringRoute(backdrop: AmapHDTileFetcher.PosterMapBackdrop?): Boolean {
        if (backdrop == null || backdrop.bitmap.isRecycled) return false
        return areAlignedPointsWithinCanvas(
            widthPx = backdrop.widthPx,
            heightPx = backdrop.heightPx,
            alignedPoints = backdrop.alignedPoints
        )
    }

    fun resolvePosterRenderMode(
        showMapBackdrop: Boolean,
        coordsCount: Int,
        hasReadyBackdrop: Boolean
    ): PosterRenderMode {
        if (coordsCount < 2) return PosterRenderMode.ROUTE_HIDDEN_PRIVACY
        if (showMapBackdrop && hasReadyBackdrop) return PosterRenderMode.MAP_BACKDROP
        return PosterRenderMode.VECTOR_FALLBACK
    }

    /**
     * Pure-math vector route projection onto a target canvas rectangle (used when offline,
     * while basemap is still loading, or when basemap display is switched off).
     */
    fun computeVectorRouteOffsets(
        coords: List<Pair<Double, Double>>,
        rectLeft: Float,
        rectTop: Float,
        rectWidth: Float,
        rectHeight: Float,
        paddingPx: Float
    ): List<Pair<Float, Float>> {
        if (coords.size < 2 || rectWidth <= 0f || rectHeight <= 0f) return emptyList()
        val avgLatRad = (coords.sumOf { it.first } / coords.size) * PI / 180.0
        val cosLat = cos(avgLatRad).coerceAtLeast(0.1)
        val xs = coords.map { it.second * cosLat }
        val ys = coords.map { it.first }
        val minX = xs.minOrNull() ?: 0.0
        val maxX = xs.maxOrNull() ?: 0.0
        val minY = ys.minOrNull() ?: 0.0
        val maxY = ys.maxOrNull() ?: 0.0
        val spanX = max(1e-6, maxX - minX)
        val spanY = max(1e-6, maxY - minY)
        val drawW = (rectWidth - paddingPx * 2f).coerceAtLeast(1f)
        val drawH = (rectHeight - paddingPx * 2f).coerceAtLeast(1f)
        val scale = min(drawW / spanX.toFloat(), drawH / spanY.toFloat())
        val offX = rectLeft + paddingPx + (drawW - spanX.toFloat() * scale) * 0.5f
        val offY = rectTop + paddingPx + (drawH - spanY.toFloat() * scale) * 0.5f
        val rectBottom = rectTop + rectHeight
        return coords.map { (lat, lon) ->
            val x = offX + ((lon * cosLat - minX).toFloat() * scale)
            val y = rectBottom - ((offY - rectTop) + ((lat - minY).toFloat() * scale))
            x to y
        }
    }

    /**
     * Slices flat aligned points returned by [AmapHDTileFetcher] back into per-segment point lists
     * matching [geoSegments] sizes. Returns null if counts do not match or no segment has >= 2 points.
     */
    fun sliceAlignedPointsBySegments(
        geoSegments: List<List<Pair<Double, Double>>>,
        flatAlignedPoints: List<Pair<Float, Float>>
    ): List<List<Pair<Float, Float>>>? {
        val validSegments = geoSegments.filter { it.size >= 2 }
        if (validSegments.isEmpty()) return null
        val expectedCount = validSegments.sumOf { it.size }
        if (flatAlignedPoints.size != expectedCount) return null
        val out = ArrayList<List<Pair<Float, Float>>>(validSegments.size)
        var offset = 0
        for (seg in validSegments) {
            out.add(flatAlignedPoints.subList(offset, offset + seg.size))
            offset += seg.size
        }
        return out
    }

    /**
     * Validates a fetched [AmapHDTileFetcher.PosterMapBackdrop] against [geoSegments] using
     * [RideSharePrivacyHelper.validateProjectedMapSegments] and canvas bounds.
     * Returns per-segment projected pixel lists if valid, or null to trigger segmented vector fallback.
     */
    fun validateBackdropSegments(
        geoSegments: List<List<Pair<Double, Double>>>,
        backdrop: AmapHDTileFetcher.PosterMapBackdrop?
    ): List<List<Pair<Float, Float>>>? {
        if (backdrop == null || backdrop.bitmap.isRecycled) return null
        if (!areAlignedPointsWithinCanvas(backdrop.widthPx, backdrop.heightPx, backdrop.alignedPoints)) {
            return null
        }
        val validGeo = geoSegments.filter { it.size >= 2 }
        val sliced = sliceAlignedPointsBySegments(validGeo, backdrop.alignedPoints) ?: return null
        val projectedDouble = sliced.map { seg ->
            seg.map { (x, y) -> x.toDouble() to y.toDouble() }
        }
        val valid = RideSharePrivacyHelper.validateProjectedMapSegments(
            geoSegments = validGeo,
            projectedSegments = projectedDouble,
            canvasWidth = backdrop.widthPx.toDouble(),
            canvasHeight = backdrop.heightPx.toDouble(),
            projectedPrivacyCircles = emptyList()
        )
        return if (valid) sliced else null
    }

    /**
     * Projects multi-segment unwrapped coordinates onto a shared planar canvas rectangle,
     * preserving independent segments (zero chords across 300m privacy circles or gaps).
     */
    fun computeVectorRouteSegmentOffsets(
        unwrappedSegments: List<List<Pair<Double, Double>>>,
        rectLeft: Float,
        rectTop: Float,
        rectWidth: Float,
        rectHeight: Float,
        paddingPx: Float
    ): List<List<Pair<Float, Float>>> {
        val validSegs = unwrappedSegments.filter { it.size >= 2 }
        val allCoords = validSegs.flatten()
        if (allCoords.size < 2 || rectWidth <= 0f || rectHeight <= 0f) return emptyList()
        val avgLatRad = (allCoords.sumOf { it.first } / allCoords.size) * PI / 180.0
        val cosLat = cos(avgLatRad).coerceAtLeast(0.1)
        val xs = allCoords.map { it.second * cosLat }
        val ys = allCoords.map { it.first }
        val minX = xs.minOrNull() ?: 0.0
        val maxX = xs.maxOrNull() ?: 0.0
        val minY = ys.minOrNull() ?: 0.0
        val maxY = ys.maxOrNull() ?: 0.0
        val spanX = max(1e-6, maxX - minX)
        val spanY = max(1e-6, maxY - minY)
        val drawW = (rectWidth - paddingPx * 2f).coerceAtLeast(1f)
        val drawH = (rectHeight - paddingPx * 2f).coerceAtLeast(1f)
        val scale = min(drawW / spanX.toFloat(), drawH / spanY.toFloat())
        val offX = rectLeft + paddingPx + (drawW - spanX.toFloat() * scale) * 0.5f
        val offY = rectTop + paddingPx + (drawH - spanY.toFloat() * scale) * 0.5f
        val rectBottom = rectTop + rectHeight
        return validSegs.map { seg ->
            seg.map { (lat, lon) ->
                val x = offX + ((lon * cosLat - minX).toFloat() * scale)
                val y = rectBottom - ((offY - rectTop) + ((lat - minY).toFloat() * scale))
                x to y
            }
        }
    }

    /**
     * Renders a crisp high-resolution share poster Bitmap using native Android Canvas (zero extra deps).
     * Caller owns the returned Bitmap and MUST call [Bitmap.recycle] after encoding.
     */
    fun renderSharePosterBitmap(
        coreTrip: RideAnalyticsTrip,
        coords: List<Pair<Double, Double>>,
        maskStartEnd: Boolean,
        showMapBackdrop: Boolean,
        backdrop: AmapHDTileFetcher.PosterMapBackdrop?,
        widthPx: Int = DEFAULT_POSTER_WIDTH_PX,
        heightPx: Int = DEFAULT_POSTER_HEIGHT_PX
    ): Bitmap {
        val segments = if (coords.size >= 2) listOf(coords) else emptyList()
        return renderSharePosterBitmapSegments(
            coreTrip = coreTrip,
            geoSegments = segments,
            maskStartEnd = maskStartEnd,
            showMapBackdrop = showMapBackdrop,
            backdrop = backdrop,
            widthPx = widthPx,
            heightPx = heightPx
        )
    }

    /**
     * Multi-segment privacy-aware share poster renderer (REPORT-08/11/12):
     * validates backdrop projection via [RideSharePrivacyHelper.validateProjectedMapSegments]
     * and strokes each segment independently with zero chords across privacy circles.
     */
    fun renderSharePosterBitmapSegments(
        coreTrip: RideAnalyticsTrip,
        geoSegments: List<List<Pair<Double, Double>>>,
        maskStartEnd: Boolean,
        showMapBackdrop: Boolean,
        backdrop: AmapHDTileFetcher.PosterMapBackdrop?,
        widthPx: Int = DEFAULT_POSTER_WIDTH_PX,
        heightPx: Int = DEFAULT_POSTER_HEIGHT_PX
    ): Bitmap {
        val safeW = widthPx.coerceIn(540, 2160)
        val safeH = heightPx.coerceIn(720, 2880)
        val bmp = Bitmap.createBitmap(safeW, safeH, Bitmap.Config.ARGB_8888)
        try {
            val canvas = Canvas(bmp)
            drawPoster(
                canvas = canvas,
                widthPx = safeW.toFloat(),
                heightPx = safeH.toFloat(),
                coreTrip = coreTrip,
                geoSegments = geoSegments.filter { it.size >= 2 },
                maskStartEnd = maskStartEnd,
                showMapBackdrop = showMapBackdrop,
                backdrop = backdrop
            )
            return bmp
        } catch (t: Throwable) {
            if (!bmp.isRecycled) bmp.recycle()
            throw t
        }
    }

    /**
     * Exports the share poster as a PNG under `cacheDir/exports/` (covered by `res/xml/file_paths.xml`),
     * immediately recycles the temporary Bitmap, and prunes older poster temp files.
     * Never blocks waiting for network: if [backdrop] is null or recycled, renders solid vector fallback immediately.
     */
    fun exportSharePosterPng(
        context: Context,
        coreTrip: RideAnalyticsTrip,
        coords: List<Pair<Double, Double>>,
        maskStartEnd: Boolean,
        showMapBackdrop: Boolean,
        backdrop: AmapHDTileFetcher.PosterMapBackdrop?
    ): File {
        val segments = if (coords.size >= 2) listOf(coords) else emptyList()
        return exportSharePosterPngSegments(
            context = context,
            coreTrip = coreTrip,
            geoSegments = segments,
            maskStartEnd = maskStartEnd,
            showMapBackdrop = showMapBackdrop,
            backdrop = backdrop
        )
    }

    fun exportSharePosterPngSegments(
        context: Context,
        coreTrip: RideAnalyticsTrip,
        geoSegments: List<List<Pair<Double, Double>>>,
        maskStartEnd: Boolean,
        showMapBackdrop: Boolean,
        backdrop: AmapHDTileFetcher.PosterMapBackdrop?
    ): File {
        val exportDir = File(context.cacheDir, "exports").apply { mkdirs() }
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val safeId = coreTrip.id.replace(Regex("[^A-Za-z0-9_-]"), "").take(12).ifEmpty { "trip" }
        val outFile = File(exportDir, "$POSTER_FILE_PREFIX$safeId-$stamp.png")

        val bitmap = renderSharePosterBitmapSegments(
            coreTrip = coreTrip,
            geoSegments = geoSegments,
            maskStartEnd = maskStartEnd,
            showMapBackdrop = showMapBackdrop,
            backdrop = backdrop
        )
        try {
            FileOutputStream(outFile).use { fos ->
                if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, fos)) {
                    throw IllegalStateException("PNG 编码失败")
                }
                fos.flush()
            }
        } finally {
            if (!bitmap.isRecycled) bitmap.recycle()
        }
        cleanupOldPosterFiles(exportDir, keepCount = MAX_CACHED_POSTER_FILES)
        return outFile
    }

    fun cleanupOldPosterFiles(exportDir: File, keepCount: Int = MAX_CACHED_POSTER_FILES) {
        val files = exportDir.listFiles { f ->
            f.isFile && f.name.startsWith(POSTER_FILE_PREFIX) && f.name.endsWith(".png")
        } ?: return
        if (files.size <= keepCount) return
        files.sortedByDescending { it.lastModified() }
            .drop(keepCount.coerceAtLeast(0))
            .forEach { runCatching { it.delete() } }
    }

    fun sharePosterPngFile(context: Context, file: File) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "image/png"
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, "九号仪表投屏 · 骑行分享海报")
            clipData = ClipData.newRawUri("骑行分享海报", uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(intent, "分享骑行海报"))
    }

    private fun drawPoster(
        canvas: Canvas,
        widthPx: Float,
        heightPx: Float,
        coreTrip: RideAnalyticsTrip,
        geoSegments: List<List<Pair<Double, Double>>>,
        maskStartEnd: Boolean,
        showMapBackdrop: Boolean,
        backdrop: AmapHDTileFetcher.PosterMapBackdrop?
    ) {
        val scale = widthPx / DEFAULT_POSTER_WIDTH_PX.toFloat()
        fun dp(v: Float): Float = v * scale

        // Outer background
        canvas.drawColor(Color.rgb(11, 16, 26))

        val cardMargin = dp(36f)
        val cardRect = RectF(cardMargin, cardMargin, widthPx - cardMargin, heightPx - cardMargin)
        val cardBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(19, 26, 38)
            style = Paint.Style.FILL
        }
        val cardStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(46, 255, 255, 255)
            style = Paint.Style.STROKE
            strokeWidth = dp(2f)
        }
        canvas.drawRoundRect(cardRect, dp(36f), dp(36f), cardBgPaint)
        canvas.drawRoundRect(cardRect, dp(36f), dp(36f), cardStrokePaint)

        val contentLeft = cardRect.left + dp(40f)
        val contentRight = cardRect.right - dp(40f)
        val contentWidth = contentRight - contentLeft
        val s = coreTrip.summary

        // Header
        val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = dp(42f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        val subPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(180, 210, 224, 245)
            textSize = dp(24f)
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.NORMAL)
        }
        var cursorY = cardRect.top + dp(78f)
        canvas.drawText("九号仪表投屏 · 骑行海报", contentLeft, cursorY, titlePaint)
        cursorY += dp(40f)
        val dateText = TripFormatUtils.formatDateHeader(s.startedAt)
        canvas.drawText(dateText, contentLeft, cursorY, subPaint)

        // Privacy pill on right of header
        if (maskStartEnd) {
            val badgeText = "起终点 300m 脱敏"
            val badgeTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.rgb(116, 214, 255)
                textSize = dp(20f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            }
            val tw = badgeTextPaint.measureText(badgeText)
            val padH = dp(18f)
            val badgeRect = RectF(
                contentRight - tw - padH * 2f,
                cursorY - dp(28f),
                contentRight,
                cursorY + dp(10f)
            )
            val badgeBg = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.argb(46, 50, 210, 255)
                style = Paint.Style.FILL
            }
            canvas.drawRoundRect(badgeRect, dp(20f), dp(20f), badgeBg)
            canvas.drawText(badgeText, badgeRect.left + padH, cursorY - dp(2f), badgeTextPaint)
        }

        // Hero map / route box (16:9 aspect ratio for 1:1 road alignment)
        cursorY += dp(36f)
        val heroHeight = contentWidth * 9f / 16f
        val heroRect = RectF(contentLeft, cursorY, contentRight, cursorY + heroHeight)
        val totalDrawablePoints = geoSegments.sumOf { it.size }
        val validatedBackdropSegments = validateBackdropSegments(geoSegments, backdrop)
        val renderMode = resolvePosterRenderMode(
            showMapBackdrop = showMapBackdrop,
            coordsCount = totalDrawablePoints,
            hasReadyBackdrop = validatedBackdropSegments != null
        )

        canvas.save()
        val heroClip = Path().apply {
            addRoundRect(heroRect, dp(24f), dp(24f), Path.Direction.CW)
        }
        canvas.clipPath(heroClip)
        canvas.drawColor(Color.rgb(13, 17, 26))

        when (renderMode) {
            PosterRenderMode.MAP_BACKDROP -> {
                val ready = backdrop!!
                val segs = validatedBackdropSegments!!
                val bmpPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
                val src = Rect(0, 0, ready.bitmap.width, ready.bitmap.height)
                canvas.drawBitmap(ready.bitmap, src, heroRect, bmpPaint)
                // Subtle dark scrim matching dialog preview
                val scrimPaint = Paint().apply {
                    color = Color.argb(51, 0, 0, 0)
                    style = Paint.Style.FILL
                }
                canvas.drawRect(heroRect, scrimPaint)

                val sx = heroRect.width() / ready.widthPx.toFloat().coerceAtLeast(1f)
                val sy = heroRect.height() / ready.heightPx.toFloat().coerceAtLeast(1f)
                val mappedSegments = segs.map { seg ->
                    seg.map { (px, py) ->
                        (heroRect.left + px * sx) to (heroRect.top + py * sy)
                    }
                }
                drawSegmentedRoutesAndMarkers(canvas, mappedSegments, scale)
            }
            PosterRenderMode.VECTOR_FALLBACK -> {
                drawHeroGrid(canvas, heroRect, scale)
                val unwrapped = RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas(geoSegments)
                val segmentOffsets = computeVectorRouteSegmentOffsets(
                    unwrappedSegments = unwrapped,
                    rectLeft = heroRect.left,
                    rectTop = heroRect.top,
                    rectWidth = heroRect.width(),
                    rectHeight = heroRect.height(),
                    paddingPx = dp(44f)
                )
                drawSegmentedRoutesAndMarkers(canvas, segmentOffsets, scale)
            }
            PosterRenderMode.ROUTE_HIDDEN_PRIVACY -> {
                drawHeroGrid(canvas, heroRect, scale)
                val noticePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = Color.argb(200, 195, 208, 228)
                    textSize = dp(26f)
                    textAlign = Paint.Align.CENTER
                }
                val notice = if (maskStartEnd) {
                    "起终点 300m 脱敏后不足 2 个轨迹点，已隐藏路线"
                } else {
                    "本趟行程无足够有效 GPS 轨迹点"
                }
                canvas.drawText(notice, heroRect.centerX(), heroRect.centerY() + dp(8f), noticePaint)
            }
        }
        canvas.restore()

        val heroBorder = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(56, 255, 255, 255)
            style = Paint.Style.STROKE
            strokeWidth = dp(2f)
        }
        canvas.drawRoundRect(heroRect, dp(24f), dp(24f), heroBorder)

        // 2x2 Primary Stats Grid
        cursorY = heroRect.bottom + dp(40f)
        val cellGap = dp(24f)
        val cellW = (contentWidth - cellGap) * 0.5f
        val cellH = dp(164f)
        val statsGrid = listOf(
            "总里程" to String.format(Locale.US, "%.2f km", s.distanceKm),
            "骑行时长" to TripFormatUtils.formatDuration(s.durationSec),
            "均速 / 极速" to String.format(Locale.US, "%.1f / %.1f km/h", s.avgSpeedKmh, s.maxSpeedKmh),
            "平均能耗" to (s.avgWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--")
        )
        for (idx in statsGrid.indices) {
            val row = idx / 2
            val col = idx % 2
            val left = contentLeft + col * (cellW + cellGap)
            val top = cursorY + row * (cellH + cellGap)
            drawStatCard(
                canvas = canvas,
                rect = RectF(left, top, left + cellW, top + cellH),
                label = statsGrid[idx].first,
                value = statsGrid[idx].second,
                scale = scale
            )
        }

        // Secondary footer metrics
        cursorY += cellH * 2f + cellGap + dp(34f)
        val footerRect = RectF(contentLeft, cursorY, contentRight, cursorY + dp(112f))
        val footerBg = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(26, 35, 50)
            style = Paint.Style.FILL
        }
        canvas.drawRoundRect(footerRect, dp(20f), dp(20f), footerBg)
        val footerLabelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(175, 190, 206, 230)
            textSize = dp(22f)
        }
        val footerValPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = dp(26f)
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        }
        val peakStr = "${s.peakPowerWatts.roundToInt()} W"
        val energyStr = String.format(Locale.US, "%.0f / %.0f Wh", s.consumedWh, s.regenWh)
        canvas.drawText("峰值输出功率", footerRect.left + dp(28f), footerRect.top + dp(44f), footerLabelPaint)
        canvas.drawText(peakStr, footerRect.left + dp(28f), footerRect.top + dp(84f), footerValPaint)
        canvas.drawText("消耗 / 回收电量", footerRect.centerX() + dp(12f), footerRect.top + dp(44f), footerLabelPaint)
        canvas.drawText(energyStr, footerRect.centerX() + dp(12f), footerRect.top + dp(84f), footerValPaint)

        // Watermark footer
        val modeTag = when (renderMode) {
            PosterRenderMode.MAP_BACKDROP -> "暗色高德路网底图"
            PosterRenderMode.VECTOR_FALLBACK -> "纯色矢量轨迹"
            PosterRenderMode.ROUTE_HIDDEN_PRIVACY -> "隐私脱敏模式"
        }
        val wmPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(135, 175, 192, 218)
            textSize = dp(20f)
            textAlign = Paint.Align.CENTER
        }
        canvas.drawText(
            "NinebotDash9hao · $modeTag",
            cardRect.centerX(),
            cardRect.bottom - dp(34f),
            wmPaint
        )
    }

    private fun drawHeroGrid(canvas: Canvas, rect: RectF, scale: Float) {
        val gridPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(20, 255, 255, 255)
            strokeWidth = 1.5f * scale
        }
        for (i in 1..4) {
            val gx = rect.left + rect.width() * (i / 5f)
            val gy = rect.top + rect.height() * (i / 5f)
            canvas.drawLine(gx, rect.top, gx, rect.bottom, gridPaint)
            canvas.drawLine(rect.left, gy, rect.right, gy, gridPaint)
        }
    }

    private fun drawSegmentedRoutesAndMarkers(
        canvas: Canvas,
        segments: List<List<Pair<Float, Float>>>,
        scale: Float
    ) {
        val validSegments = segments.filter { it.size >= 2 }
        if (validSegments.isEmpty()) return
        val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(130, 0, 0, 0)
            style = Paint.Style.STROKE
            strokeWidth = 12f * scale
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(50, 210, 255)
            style = Paint.Style.STROKE
            strokeWidth = 7f * scale
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        for (points in validSegments) {
            val path = Path().apply {
                moveTo(points.first().first, points.first().second)
                for (i in 1 until points.size) {
                    lineTo(points[i].first, points[i].second)
                }
            }
            canvas.drawPath(path, haloPaint)
            canvas.drawPath(path, linePaint)
        }

        val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.FILL
        }
        val startPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(52, 199, 89)
            style = Paint.Style.FILL
        }
        val endPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(255, 149, 0)
            style = Paint.Style.FILL
        }
        val startPt = validSegments.first().first()
        val endPt = validSegments.last().last()
        canvas.drawCircle(startPt.first, startPt.second, 13f * scale, ringPaint)
        canvas.drawCircle(startPt.first, startPt.second, 9f * scale, startPaint)
        canvas.drawCircle(endPt.first, endPt.second, 13f * scale, ringPaint)
        canvas.drawCircle(endPt.first, endPt.second, 9f * scale, endPaint)
    }

    private fun drawStatCard(
        canvas: Canvas,
        rect: RectF,
        label: String,
        value: String,
        scale: Float
    ) {
        val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(26, 35, 50)
            style = Paint.Style.FILL
        }
        canvas.drawRoundRect(rect, 20f * scale, 20f * scale, bgPaint)

        val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(180, 190, 206, 230)
            textSize = 24f * scale
        }
        val valuePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = 38f * scale
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        }
        // Shrink text size slightly if value is wide
        val maxValW = rect.width() - 56f * scale
        while (valuePaint.measureText(value) > maxValW && valuePaint.textSize > 24f * scale) {
            valuePaint.textSize -= 2f * scale
        }
        canvas.drawText(label, rect.left + 28f * scale, rect.top + 54f * scale, labelPaint)
        canvas.drawText(value, rect.left + 28f * scale, rect.top + 118f * scale, valuePaint)
    }
}
