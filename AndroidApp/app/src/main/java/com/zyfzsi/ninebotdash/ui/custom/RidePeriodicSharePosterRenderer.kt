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
import android.graphics.RectF
import android.graphics.Typeface
import androidx.core.content.FileProvider
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrip
import com.zyfzsi.ninebotdash.core.custom.RidePeriodicFootprintTrack
import com.zyfzsi.ninebotdash.core.custom.RidePeriodicReport
import com.zyfzsi.ninebotdash.core.custom.RidePeriodicReportEngine
import com.zyfzsi.ninebotdash.core.custom.RideSharePrivacyHelper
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

/**
 * Pure Android Canvas + Bitmap offscreen renderer for periodic riding reports (Week / Month / Year).
 *
 * Security & privacy invariants (REPORT-01 / REPORT-03 / REPORT-07 / REPORT-08 / REPORT-10):
 * - Renders ONLY from the immutable `matchedTrips` snapshot filtered by `report.matchedTripIds`.
 * - Strokes every polyline segment in `RidePeriodicFootprintTrack.segments` independently (zero chords
 *   crossing 300m privacy circles).
 * - Strictly hides electricity cost whenever `electricityCostEnabled == false`.
 */
object RidePeriodicSharePosterRenderer {
    const val DEFAULT_WIDTH_PX = 1080
    const val DEFAULT_HEIGHT_PX = 1680
    private const val MAX_CACHED_FILES = 3
    private const val FILE_PREFIX = "NinebotDash-PeriodicReport-"

    /**
     * Builds per-segment privacy-aware footprint polylines from an immutable matched-trips snapshot.
     * Each returned segment is a contiguous visible polyline with >= 2 points (never reconnected across
     * masked privacy circles).
     */
    fun buildFootprintSegments(
        matchedTrips: List<RideAnalyticsTrip>,
        maskStartEnd: Boolean,
        maxTracks: Int = RidePeriodicReportEngine.MAX_FOOTPRINT_TRACKS,
        privacyPolicy: com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy? = null
    ): List<List<Pair<Double, Double>>> {
        // P2-04 / F06: Reuse RidePeriodicReportEngine.buildFootprint directly so poster and report share
        // identical distance-priority Top-40 selection, custom privacy zones + 300m masking, and independent segments.
        val footprint = RidePeriodicReportEngine.buildFootprint(
            trips = matchedTrips,
            maskStartEnd = maskStartEnd,
            privacyPolicy = privacyPolicy
        )
        val tracks = if (maxTracks < footprint.tracks.size) {
            footprint.tracks.take(maxTracks.coerceAtLeast(0))
        } else {
            footprint.tracks
        }
        return footprintTracksToPlanarSegments(tracks)
    }

    /**
     * Converts precomputed [RidePeriodicFootprintTrack] list into unwrapped planar segments.
     */
    fun footprintTracksToPlanarSegments(
        tracks: List<RidePeriodicFootprintTrack>
    ): List<List<Pair<Double, Double>>> {
        val raw = tracks.flatMap { track ->
            track.segments.mapNotNull { seg ->
                if (seg.size >= 2) seg.map { Pair(it.latitude, it.longitude) } else null
            }
        }
        return RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas(raw).filter { it.size >= 2 }
    }

    /**
     * Projects unwrapped geographic segments onto a target rectangle independently per segment.
     */
    fun projectSegmentsToCanvas(
        unwrappedSegments: List<List<Pair<Double, Double>>>,
        rectLeft: Float,
        rectTop: Float,
        rectWidth: Float,
        rectHeight: Float,
        paddingPx: Float
    ): List<List<Pair<Float, Float>>> {
        val allPts = unwrappedSegments.flatten()
        if (allPts.size < 2 || rectWidth <= 0f || rectHeight <= 0f) return emptyList()

        val avgLatRad = (allPts.sumOf { it.first } / allPts.size) * PI / 180.0
        val cosLat = cos(avgLatRad).coerceAtLeast(0.1)
        val xs = allPts.map { it.second * cosLat }
        val ys = allPts.map { it.first }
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

        return unwrappedSegments.mapNotNull { seg ->
            if (seg.size < 2) return@mapNotNull null
            seg.map { (lat, lon) ->
                val x = offX + ((lon * cosLat - minX).toFloat() * scale)
                val y = rectBottom - ((offY - rectTop) + ((lat - minY).toFloat() * scale))
                x to y
            }
        }
    }

    /**
     * Renders the periodic report poster into an offscreen ARGB_8888 Bitmap.
     * Caller owns the returned Bitmap and MUST recycle it when finished.
     */
    fun renderPeriodicPosterBitmap(
        report: RidePeriodicReport,
        matchedTrips: List<RideAnalyticsTrip>,
        maskStartEnd: Boolean,
        isDarkTheme: Boolean,
        electricityCostEnabled: Boolean,
        filterSummary: String? = null,
        widthPx: Int = DEFAULT_WIDTH_PX,
        heightPx: Int = DEFAULT_HEIGHT_PX,
        privacyPolicy: com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy? = null
    ): Bitmap {
        val safeW = widthPx.coerceIn(540, 2160)
        val safeH = heightPx.coerceIn(840, 3240)
        val bmp = Bitmap.createBitmap(safeW, safeH, Bitmap.Config.ARGB_8888)
        try {
            val canvas = Canvas(bmp)
            drawPeriodicPoster(
                canvas = canvas,
                widthPx = safeW.toFloat(),
                heightPx = safeH.toFloat(),
                report = report,
                matchedTrips = matchedTrips,
                maskStartEnd = maskStartEnd,
                isDarkTheme = isDarkTheme,
                electricityCostEnabled = electricityCostEnabled,
                filterSummary = filterSummary,
                privacyPolicy = privacyPolicy
            )
            return bmp
        } catch (t: Throwable) {
            if (!bmp.isRecycled) bmp.recycle()
            throw t
        }
    }

    /**
     * Exports the periodic report poster PNG to `cacheDir/exports/` (covered by `file_paths.xml`)
     * for sharing via `FileProvider`.
     */
    fun exportPeriodicPosterPng(
        context: Context,
        report: RidePeriodicReport,
        matchedTrips: List<RideAnalyticsTrip>,
        maskStartEnd: Boolean,
        isDarkTheme: Boolean,
        electricityCostEnabled: Boolean,
        filterSummary: String? = null,
        privacyPolicy: com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy? = null
    ): File {
        if (privacyPolicy != null && !privacyPolicy.isStorageHealthy) {
            throw com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.StorageUnavailable(
                privacyPolicy.storageFailureReason ?: "隐私区域存储不可用"
            )
        }
        val exportDir = File(context.cacheDir, "exports").apply { mkdirs() }
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val safePeriod = report.periodKey.id.replace(Regex("[^A-Za-z0-9_-]"), "")
        val outFile = File(exportDir, "$FILE_PREFIX$safePeriod-$stamp.png")

        val bitmap = renderPeriodicPosterBitmap(
            report = report,
            matchedTrips = matchedTrips,
            maskStartEnd = maskStartEnd,
            isDarkTheme = isDarkTheme,
            electricityCostEnabled = electricityCostEnabled,
            filterSummary = filterSummary,
            privacyPolicy = privacyPolicy
        )
        try {
            FileOutputStream(outFile).use { fos ->
                if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, fos)) {
                    throw IllegalStateException("周期报告海报 PNG 编码失败")
                }
                fos.flush()
            }
        } finally {
            if (!bitmap.isRecycled) bitmap.recycle()
        }
        cleanupOldPosterFiles(exportDir, keepCount = MAX_CACHED_FILES)
        return outFile
    }

    fun cleanupOldPosterFiles(exportDir: File, keepCount: Int = MAX_CACHED_FILES) {
        val files = exportDir.listFiles { f ->
            f.isFile && f.name.startsWith(FILE_PREFIX) && f.name.endsWith(".png")
        } ?: return
        if (files.size <= keepCount) return
        files.sortedByDescending { it.lastModified() }
            .drop(keepCount.coerceAtLeast(0))
            .forEach { runCatching { it.delete() } }
    }

    fun sharePeriodicPosterPngFile(context: Context, file: File, periodTitle: String) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "image/png"
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, "九号仪表投屏 · $periodTitle")
            clipData = ClipData.newRawUri("骑行周期报告海报", uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(intent, "分享骑行周期报告"))
    }

    private fun drawPeriodicPoster(
        canvas: Canvas,
        widthPx: Float,
        heightPx: Float,
        report: RidePeriodicReport,
        matchedTrips: List<RideAnalyticsTrip>,
        maskStartEnd: Boolean,
        isDarkTheme: Boolean,
        electricityCostEnabled: Boolean,
        filterSummary: String?,
        privacyPolicy: com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy? = null
    ) {
        val scale = widthPx / DEFAULT_WIDTH_PX.toFloat()
        fun dp(v: Float): Float = v * scale

        // Theme palette
        val bgOuter = if (isDarkTheme) Color.rgb(11, 16, 26) else Color.rgb(241, 245, 249)
        val bgCard = if (isDarkTheme) Color.rgb(19, 26, 38) else Color.WHITE
        val bgCell = if (isDarkTheme) Color.rgb(26, 35, 50) else Color.rgb(248, 250, 252)
        val bgMap = if (isDarkTheme) Color.rgb(13, 18, 28) else Color.rgb(236, 242, 248)
        val strokeOuter = if (isDarkTheme) Color.argb(46, 255, 255, 255) else Color.argb(28, 15, 23, 42)
        val textPrimary = if (isDarkTheme) Color.WHITE else Color.rgb(15, 23, 42)
        val textSecondary = if (isDarkTheme) Color.argb(185, 198, 212, 234) else Color.rgb(100, 116, 139)
        val accentBlue = if (isDarkTheme) Color.rgb(56, 189, 248) else Color.rgb(2, 132, 199)
        val accentGreen = if (isDarkTheme) Color.rgb(52, 211, 153) else Color.rgb(5, 150, 105)
        val accentOrange = if (isDarkTheme) Color.rgb(251, 146, 60) else Color.rgb(234, 88, 12)

        canvas.drawColor(bgOuter)

        val margin = dp(34f)
        val cardRect = RectF(margin, margin, widthPx - margin, heightPx - margin)
        val cardPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = bgCard; style = Paint.Style.FILL }
        val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = strokeOuter
            style = Paint.Style.STROKE
            strokeWidth = dp(2f)
        }
        canvas.drawRoundRect(cardRect, dp(34f), dp(34f), cardPaint)
        canvas.drawRoundRect(cardRect, dp(34f), dp(34f), borderPaint)

        val left = cardRect.left + dp(38f)
        val right = cardRect.right - dp(38f)
        val contentW = right - left

        // 1. Header
        val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = textPrimary
            textSize = dp(42f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        val subPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = textSecondary
            textSize = dp(22f)
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.NORMAL)
        }
        var y = cardRect.top + dp(74f)
        canvas.drawText("骑行${report.periodKey.kind.displayName} · ${report.periodKey.title}", left, y, titlePaint)
        y += dp(38f)
        val subtitle = buildString {
            append(report.dateRangeText)
            if (report.isInProgress) append("（进行中）")
            if (!filterSummary.isNullOrBlank()) append(" · $filterSummary")
        }
        canvas.drawText(subtitle, left, y, subPaint)

        if (maskStartEnd) {
            val badge = "起终点 300m 脱敏"
            val bp = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = accentBlue
                textSize = dp(19f)
                typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            }
            val bw = bp.measureText(badge)
            val bRect = RectF(right - bw - dp(30f), y - dp(26f), right, y + dp(10f))
            val bgBadge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.argb(38, Color.red(accentBlue), Color.green(accentBlue), Color.blue(accentBlue))
                style = Paint.Style.FILL
            }
            canvas.drawRoundRect(bRect, dp(18f), dp(18f), bgBadge)
            canvas.drawText(badge, bRect.left + dp(15f), y - dp(1f), bp)
        }

        // 2. Footprint map canvas (multi-segment independent stroke, 0 chords crossing privacy circles)
        y += dp(30f)
        val mapH = dp(410f)
        val mapRect = RectF(left, y, right, y + mapH)
        canvas.save()
        val mapClip = Path().apply { addRoundRect(mapRect, dp(24f), dp(24f), Path.Direction.CW) }
        canvas.clipPath(mapClip)
        canvas.drawColor(bgMap)

        val gridPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (isDarkTheme) Color.argb(18, 255, 255, 255) else Color.argb(22, 15, 23, 42)
            strokeWidth = dp(1.5f)
        }
        for (i in 1..4) {
            val gx = mapRect.left + mapRect.width() * (i / 5f)
            val gy = mapRect.top + mapRect.height() * (i / 5f)
            canvas.drawLine(gx, mapRect.top, gx, mapRect.bottom, gridPaint)
            canvas.drawLine(mapRect.left, gy, mapRect.right, gy, gridPaint)
        }

        val unwrappedSegments = buildFootprintSegments(
            matchedTrips = matchedTrips,
            maskStartEnd = maskStartEnd,
            privacyPolicy = privacyPolicy
        )
        val projectedSegments = projectSegmentsToCanvas(
            unwrappedSegments = unwrappedSegments,
            rectLeft = mapRect.left,
            rectTop = mapRect.top,
            rectWidth = mapRect.width(),
            rectHeight = mapRect.height(),
            paddingPx = dp(36f)
        )

        if (projectedSegments.isNotEmpty()) {
            val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = if (isDarkTheme) Color.argb(90, 56, 189, 248) else Color.argb(50, 2, 132, 199)
                style = Paint.Style.STROKE
                strokeWidth = dp(9f)
                strokeCap = Paint.Cap.ROUND
                strokeJoin = Paint.Join.ROUND
            }
            val segPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = accentBlue
                style = Paint.Style.STROKE
                strokeWidth = dp(4.5f)
                strokeCap = Paint.Cap.ROUND
                strokeJoin = Paint.Join.ROUND
            }
            // REPORT-07/08/10: Stroke EVERY visible segment independently so zero chords cross masked circles.
            for (seg in projectedSegments) {
                if (seg.size < 2) continue
                val path = Path().apply {
                    moveTo(seg.first().first, seg.first().second)
                    for (i in 1 until seg.size) {
                        lineTo(seg[i].first, seg[i].second)
                    }
                }
                canvas.drawPath(path, haloPaint)
                canvas.drawPath(path, segPaint)
            }
        } else {
            val emptyPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = textSecondary
                textSize = dp(24f)
                textAlign = Paint.Align.CENTER
            }
            val msg = if (maskStartEnd && matchedTrips.isNotEmpty()) {
                "起终点 300m 脱敏后无足够可见轨迹段"
            } else {
                "本周期暂无可见 GPS 骑行足迹"
            }
            canvas.drawText(msg, mapRect.centerX(), mapRect.centerY() + dp(8f), emptyPaint)
        }
        canvas.restore()
        canvas.drawRoundRect(mapRect, dp(24f), dp(24f), borderPaint)

        // 3. Core 2x2 KPI grid
        y = mapRect.bottom + dp(32f)
        val gap = dp(20f)
        val cellW = (contentW - gap) * 0.5f
        val cellH = dp(142f)
        val kpis = listOf(
            Triple("周期总里程", String.format(Locale.US, "%.1f km", report.summary.totalDistanceKm), accentBlue),
            Triple("活跃天数 / 连骑", "${report.activeRidingDays} 天 · 连骑 ${report.longestStreakDays} 天", accentGreen),
            Triple("骑行时长", TripFormatUtils.formatDuration(report.summary.totalDurationSec), textPrimary),
            Triple("骑行次数", "${report.summary.tripCount} 次", accentOrange)
        )
        for (i in kpis.indices) {
            val r = i / 2
            val c = i % 2
            val rect = RectF(left + c * (cellW + gap), y + r * (cellH + gap), left + c * (cellW + gap) + cellW, y + r * (cellH + gap) + cellH)
            drawMetricBox(canvas, rect, bgCell, textSecondary, kpis[i].first, kpis[i].second, kpis[i].third, scale)
        }

        // 4. Energy & Cost summary card (REPORT-03: electricity cost strictly gated)
        y += cellH * 2f + gap + dp(26f)
        val energyH = dp(188f)
        val energyRect = RectF(left, y, right, y + energyH)
        val cellPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = bgCell; style = Paint.Style.FILL }
        canvas.drawRoundRect(energyRect, dp(22f), dp(22f), cellPaint)

        val secTitlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = textPrimary
            textSize = dp(25f)
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = textSecondary; textSize = dp(21f) }
        val valPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = textPrimary
            textSize = dp(26f)
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        }
        canvas.drawText("能耗与动能回收", energyRect.left + dp(26f), energyRect.top + dp(44f), secTitlePaint)

        val ec = report.energyAndCost
        val avgWhText = ec.avgWhPerKm?.let { String.format(Locale.US, "%.1f Wh/km", it) } ?: "--"
        val regenKmText = ec.regenEquivalentKm?.let { String.format(Locale.US, "+%.1f km", it) } ?: "--"
        val consumedText = String.format(Locale.US, "%.0f / %.0f Wh", ec.totalConsumedWh, ec.totalRegenWh)
        val col1X = energyRect.left + dp(26f)
        val col2X = energyRect.left + energyRect.width() * 0.36f
        val col3X = energyRect.left + energyRect.width() * 0.68f
        canvas.drawText("平均能耗", col1X, energyRect.top + dp(88f), labelPaint)
        canvas.drawText(avgWhText, col1X, energyRect.top + dp(126f), valPaint)
        canvas.drawText("消耗 / 回收", col2X, energyRect.top + dp(88f), labelPaint)
        canvas.drawText(consumedText, col2X, energyRect.top + dp(126f), valPaint)
        if (electricityCostEnabled) {
            val costText = ec.gridSideCostYuan?.let { String.format(Locale.US, "¥%.2f", it) } ?: "--"
            canvas.drawText("估算电费", col3X, energyRect.top + dp(88f), labelPaint)
            canvas.drawText(costText, col3X, energyRect.top + dp(126f), valPaint)
        } else {
            canvas.drawText("回充折算", col3X, energyRect.top + dp(88f), labelPaint)
            canvas.drawText(regenKmText, col3X, energyRect.top + dp(126f), valPaint)
        }
        val regenNote = if (electricityCostEnabled) {
            "动能回收折算里程 $regenKmText · 等效电池循环 ${report.batteryUsage.equivalentFullCycles?.let { String.format(Locale.US, "%.2f 次", it) } ?: "--"}"
        } else {
            "已隐藏电费统计 · 等效电池循环 ${report.batteryUsage.equivalentFullCycles?.let { String.format(Locale.US, "%.2f 次", it) } ?: "--"}"
        }
        canvas.drawText(regenNote, col1X, energyRect.top + dp(164f), labelPaint)

        // 5. Personal Records (up to 4 highlights)
        y = energyRect.bottom + dp(26f)
        val prRect = RectF(left, y, right, cardRect.bottom - dp(86f))
        canvas.drawRoundRect(prRect, dp(22f), dp(22f), cellPaint)
        canvas.drawText("本周期亮点纪录", prRect.left + dp(26f), prRect.top + dp(44f), secTitlePaint)

        val prs = report.personalRecords.take(4)
        if (prs.isEmpty()) {
            canvas.drawText("暂无符合条件的周期纪录", prRect.left + dp(26f), prRect.top + dp(96f), labelPaint)
        } else {
            var py = prRect.top + dp(92f)
            val rowStep = dp(48f)
            val prBadgePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = accentOrange
                textSize = dp(18f)
                typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
            }
            for (pr in prs) {
                if (py > prRect.bottom - dp(16f)) break
                canvas.drawText(pr.title, prRect.left + dp(26f), py, labelPaint)
                val valStr = pr.valueText
                val vw = valPaint.measureText(valStr)
                canvas.drawText(valStr, prRect.right - dp(26f) - vw, py, valPaint)
                if (pr.isAllTimePR) {
                    val tag = "NEW PR"
                    val tw = prBadgePaint.measureText(tag)
                    canvas.drawText(tag, prRect.right - dp(40f) - vw - tw, py, prBadgePaint)
                }
                py += rowStep
            }
        }

        // 6. Watermark footer
        val wmPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = textSecondary
            textSize = dp(20f)
            textAlign = Paint.Align.CENTER
        }
        val themeTag = if (isDarkTheme) "深色海报" else "浅色海报"
        canvas.drawText(
            "NinebotDash9hao · 周期骑行报告 · $themeTag",
            cardRect.centerX(),
            cardRect.bottom - dp(32f),
            wmPaint
        )
    }

    private fun drawMetricBox(
        canvas: Canvas,
        rect: RectF,
        bgColor: Int,
        labelColor: Int,
        label: String,
        value: String,
        valueColor: Int,
        scale: Float
    ) {
        val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = bgColor; style = Paint.Style.FILL }
        canvas.drawRoundRect(rect, 20f * scale, 20f * scale, bgPaint)
        val lp = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = labelColor; textSize = 22f * scale }
        val vp = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = valueColor
            textSize = 34f * scale
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        }
        val maxW = rect.width() - 48f * scale
        while (vp.measureText(value) > maxW && vp.textSize > 20f * scale) {
            vp.textSize -= 2f * scale
        }
        canvas.drawText(label, rect.left + 24f * scale, rect.top + 48f * scale, lp)
        canvas.drawText(value, rect.left + 24f * scale, rect.top + 106f * scale, vp)
    }
}
