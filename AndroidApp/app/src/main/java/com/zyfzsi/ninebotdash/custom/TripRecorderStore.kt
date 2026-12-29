// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.custom.RideHistoryMetrics
import com.zyfzsi.ninebotdash.core.custom.RideHistorySample
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.AccessDeniedException
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.BasicFileAttributes
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * A single downsampled GPS + telemetry point stored in a recorded ride track.
 * Sampled at >= 1 Hz or >= 5 m displacement by [CustomRideSessionHub].
 */
data class TripTrackPoint(
    override val timestamp: Double,
    val latitude: Double,
    val longitude: Double,
    override val altitudeMeters: Double = 0.0,
    override val speedKmh: Double,
    val powerWatts: Double? = null,
    val cellDeltaMv: Int? = null,
    val voltageV: Double? = null,
    val currentA: Double? = null,
    val socPercent: Int? = null,
    val gearRaw: Int? = null,
    val horizontalAccuracyMeters: Double? = null,
    val cellDeltaSampleTimestamp: Double? = null
) : RideHistorySample {
    val hasValidCoordinate: Boolean
        get() = TripGeoMath.isValidCoordinate(latitude, longitude)

    val hasValidSpeed: Boolean
        get() = speedKmh.isFinite() && speedKmh >= 0.0

    val validSpeedKmh: Double?
        get() = if (hasValidSpeed) speedKmh else null

    val hasValidAltitude: Boolean
        get() = hasValidCoordinate && altitudeMeters.isFinite() && abs(altitudeMeters) > 0.01

    companion object {
        /** Sentinel stored in `speedKmh` when no credible speed reading was available (distinct from real 0 km/h stop). */
        const val MISSING_SPEED_SENTINEL: Double = -1.0
    }
}

/**
 * Explicit segment boundary descriptor (1:1 Swift `TripSegmentDescriptor` wire schema).
 * Populated for merged/split trips and multi-segment GPX/CSV imports; `null` for single-session trips.
 */
data class TripSegmentDescriptor(
    val id: String = UUID.randomUUID().toString(),
    val sourceTripId: String? = null,
    val startedAt: Double,
    val endedAt: Double,
    val pointStartIndex: Int,
    val pointCount: Int,
    val distanceKm: Double,
    val movingDurationSec: Double,
    val stopGapBeforeSec: Double? = null
) {
    companion object {
        fun buildFromSegmentIds(
            points: List<TripTrackPoint>,
            segmentIds: List<Int>
        ): List<TripSegmentDescriptor>? {
            if (points.isEmpty() || points.size != segmentIds.size) return null
            val runs = mutableListOf<Pair<Int, Int>>() // (startIdx, count)
            var runStart = 0
            for (i in 1 until points.size) {
                if (segmentIds[i] != segmentIds[i - 1]) {
                    runs.add(runStart to (i - runStart))
                    runStart = i
                }
            }
            runs.add(runStart to (points.size - runStart))
            if (runs.size <= 1) return null

            val out = ArrayList<TripSegmentDescriptor>(runs.size)
            var prevEndTs: Double? = null
            runs.forEachIndexed { idx, (start, count) ->
                val slice = points.subList(start, start + count)
                val segStartTs = slice.first().timestamp
                val segEndTs = max(segStartTs, slice.last().timestamp)
                var distM = 0.0
                var movingSec = 0.0
                for (j in 1 until slice.size) {
                    val a = slice[j - 1]
                    val b = slice[j]
                    val d = TripGeoMath.haversineMeters(a.latitude, a.longitude, b.latitude, b.longitude)
                    if (d.isFinite() && d < 5000.0) distM += d
                    val dt = b.timestamp - a.timestamp
                    if (dt.isFinite() && dt > 0.0 && dt <= 60.0 && (b.validSpeedKmh ?: 0.0) >= 2.0) {
                        movingSec += dt
                    }
                }
                val gap = prevEndTs?.let { max(0.0, segStartTs - it) }
                out.add(
                    TripSegmentDescriptor(
                        id = "seg-${idx + 1}",
                        sourceTripId = null,
                        startedAt = segStartTs,
                        endedAt = segEndTs,
                        pointStartIndex = start,
                        pointCount = count,
                        distanceKm = distM / 1000.0,
                        movingDurationSec = movingSec,
                        stopGapBeforeSec = gap
                    )
                )
                prevEndTs = segEndTs
            }
            return out
        }
    }
}

/**
 * Edit provenance metadata (1:1 Swift `TripEditLineage` wire schema).
 */
data class TripEditLineage(
    val editId: String,
    val kind: String,
    val editedAt: Double,
    val sourceTripIds: List<String> = emptyList(),
    val siblingResultIds: List<String> = emptyList(),
    val splitTimestamp: Double? = null,
    val partIndex: Int? = null,
    val restoredFromTripId: String? = null
)

/**
 * Complete persisted ride record (summary + downsampled trajectory + optional Swift-compatible segments/editLineage).
 * Exact 1:1 port of iOS `RecordedTrip`.
 */
data class RecordedTrip(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val summary: CustomTripArchiveSummary,
    val trackPoints: List<TripTrackPoint>,
    val segments: List<TripSegmentDescriptor>? = null,
    val editLineage: TripEditLineage? = null
) {
    val id: String get() = summary.id

    // Not part of the data class constructor, persistence, digest or edit lineage.
    internal val historyView: RecordedTrip by lazy {
        if (trackPoints.size < 2) return@lazy this
        val metrics = RideHistoryMetrics.analyze(
            trackPoints, segments?.mapTo(mutableSetOf()) { it.pointStartIndex }.orEmpty(),
            summary.maxSpeedKmh, summary.elevationGainMeters, summary.elevationLossMeters
        )
        if (metrics.maxSpeedKmh == summary.maxSpeedKmh &&
            metrics.elevationGainMeters == summary.elevationGainMeters &&
            metrics.elevationLossMeters == summary.elevationLossMeters
        ) this else copy(summary = summary.copy(
            maxSpeedKmh = metrics.maxSpeedKmh,
            elevationGainMeters = metrics.elevationGainMeters,
            elevationLossMeters = metrics.elevationLossMeters
        ))
    }

    /**
     * Returns disjoint track point segments honoring explicit [segments] boundaries when present and valid.
     */
    fun segmentedTrackPoints(): List<List<TripTrackPoint>> {
        val segs = segments?.takeIf { it.isNotEmpty() } ?: return listOf(trackPoints)
        val out = ArrayList<List<TripTrackPoint>>(segs.size)
        val total = trackPoints.size.toLong()
        for (seg in segs) {
            val start = seg.pointStartIndex
            val count = seg.pointCount
            val endLong = start.toLong() + count.toLong()
            if (start >= 0 && count > 0 && endLong <= total) {
                out.add(trackPoints.subList(start, endLong.toInt()))
            }
        }
        return if (out.isNotEmpty()) out else listOf(trackPoints)
    }

    fun updatingNote(
        note: String?,
        at: Double = System.currentTimeMillis() / 1000.0
    ): RecordedTrip {
        val trimmed = note?.trim()
        val normalizedNote = if (!trimmed.isNullOrEmpty()) trimmed else null
        return copy(
            schemaVersion = maxOf(schemaVersion, CURRENT_SCHEMA_VERSION),
            summary = summary.withUpdatedNote(normalizedNote, updatedAt = at)
        )
    }

    companion object {
        const val CURRENT_SCHEMA_VERSION: Int = 2
    }
}

/** Display and reporting only. Keep the receiver for edits, sync, backup and raw exports. */
fun RecordedTrip.recalculatingHistoryMetrics(): RecordedTrip = historyView

/**
 * A sequenced wrapper for a [TripTrackPoint] persisted in `track.jsonl`.
 * Preserves all [TripTrackPoint] JSON fields intact under `"point"` while adding a strictly consecutive `"seq"` starting at 1.
 */
data class SequencedTripTrackPoint(
    val seq: Int,
    val point: TripTrackPoint
)

/** Pure geodesic helpers for trajectory filtering & distance downsampling. */
object TripGeoMath {
    private const val EARTH_RADIUS_METERS = 6_371_000.0

    fun isValidCoordinate(latitude: Double, longitude: Double): Boolean {
        if (!latitude.isFinite() || !longitude.isFinite()) return false
        if (latitude < -90.0 || latitude > 90.0 || longitude < -180.0 || longitude > 180.0) {
            return false
        }
        // Reject exact (0, 0) uninitialized coordinate
        if (abs(latitude) < 1e-6 && abs(longitude) < 1e-6) {
            return false
        }
        return true
    }

    /**
     * Converts a persisted WGS-84 track coordinate into GCJ-02 for mainland China map rendering
     * (Amap tiles). Coordinates outside mainland China are returned unchanged.
     * Never mutates stored track points or GPX/CSV exports.
     */
    fun toDisplayCoordinate(latitude: Double, longitude: Double): Pair<Double, Double> {
        val converted = com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath.wgs84ToGcj02(
            com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint(latitude, longitude)
        )
        return converted.latitude to converted.longitude
    }

    fun haversineMeters(
        lat1: Double,
        lon1: Double,
        lat2: Double,
        lon2: Double
    ): Double {
        val dLat = (lat2 - lat1) * PI / 180.0
        val dLon = (lon2 - lon1) * PI / 180.0
        val rLat1 = lat1 * PI / 180.0
        val rLat2 = lat2 * PI / 180.0
        val a = sin(dLat / 2.0) * sin(dLat / 2.0) +
            cos(rLat1) * cos(rLat2) * sin(dLon / 2.0) * sin(dLon / 2.0)
        val c = 2.0 * atan2(sqrt(max(0.0, a)), sqrt(max(0.0, 1.0 - a)))
        return EARTH_RADIUS_METERS * c
    }

    /**
     * Splits track points into contiguous valid-coordinate segments, breaking on any `(0, 0)`
     * coordinate-less telemetry point so maps, GPX `<trkseg>`, and privacy masks never draw
     * straight lines across GPS blind spots.
     */
    fun splitIntoValidCoordinateSegments(points: List<TripTrackPoint>): List<List<TripTrackPoint>> {
        val segments = ArrayList<List<TripTrackPoint>>()
        var current = ArrayList<TripTrackPoint>()
        for (pt in points) {
            if (pt.hasValidCoordinate) {
                current.add(pt)
            } else if (current.isNotEmpty()) {
                segments.add(current)
                current = ArrayList()
            }
        }
        if (current.isNotEmpty()) {
            segments.add(current)
        }
        return segments
    }
}

/** Pure GPX 1.1 & CSV exporter for Insta360 / GoPro / Jianying / Telemetry Overlay workflows. */
object TripExportFormatter {
    private fun iso8601UTC(timestampSec: Double): String {
        val ms = if (timestampSec.isFinite()) (timestampSec * 1000.0).toLong() else 0L
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        fmt.timeZone = TimeZone.getTimeZone("UTC")
        return fmt.format(Date(ms))
    }

    private fun xmlEscape(raw: String): String = buildString(raw.length + 16) {
        for (ch in raw) {
            when (ch) {
                '&' -> append("&amp;")
                '<' -> append("&lt;")
                '>' -> append("&gt;")
                '"' -> append("&quot;")
                '\'' -> append("&apos;")
                else -> append(ch)
            }
        }
    }

    private fun fmt(value: Double, digits: Int): String =
        String.format(Locale.US, "%.${digits}f", value)

    fun suggestedFileName(trip: RecordedTrip, ext: String): String {
        val ms = if (trip.summary.startedAt.isFinite()) (trip.summary.startedAt * 1000.0).toLong() else 0L
        val df = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US)
        df.timeZone = TimeZone.getDefault()
        return "NinebotDash_${df.format(Date(ms))}.$ext"
    }

    fun makeGPX(trip: RecordedTrip, title: String? = null): String {
        val name = xmlEscape(title ?: "九号骑行记录 ${fmt(trip.summary.distanceKm, 2)} km")
        val avgWhText = trip.summary.avgWhPerKm?.takeIf { it.isFinite() }?.let { "${fmt(it, 1)} Wh/km" } ?: "--"
        val desc = xmlEscape(
            "里程 ${fmt(trip.summary.distanceKm, 2)} km · 均速 ${fmt(trip.summary.avgSpeedKmh, 1)} km/h · 极速 ${fmt(trip.summary.maxSpeedKmh, 1)} km/h · 能耗 $avgWhText"
        )

        val sb = StringBuilder(trip.trackPoints.size * 220 + 512)
        sb.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n")
        sb.append("<gpx version=\"1.1\" creator=\"NinebotDash9hao\" xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:nd=\"https://github.com/qbqb14159/NinebotDash9hao/gpx/1\">\n")
        sb.append("  <metadata>\n")
        sb.append("    <name>").append(name).append("</name>\n")
        sb.append("    <desc>").append(desc).append("</desc>\n")
        sb.append("    <time>").append(iso8601UTC(trip.summary.startedAt)).append("</time>\n")
        val metaExt = mutableListOf<String>()
        trip.summary.movingDurationSec?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:moving_duration_sec>${fmt(it, 1)}</nd:moving_duration_sec>")
        }
        trip.summary.movingAvgSpeedKmh?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:moving_avg_speed_kmh>${fmt(it, 2)}</nd:moving_avg_speed_kmh>")
        }
        trip.summary.elevationGainMeters?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:elevation_gain_m>${fmt(it, 1)}</nd:elevation_gain_m>")
        }
        trip.summary.elevationLossMeters?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:elevation_loss_m>${fmt(it, 1)}</nd:elevation_loss_m>")
        }
        trip.summary.startSocPercent?.let {
            metaExt.add("      <nd:start_soc_pct>$it</nd:start_soc_pct>")
        }
        trip.summary.endSocPercent?.let {
            metaExt.add("      <nd:end_soc_pct>$it</nd:end_soc_pct>")
        }
        trip.summary.bmsConsumedAhDelta?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:bms_consumed_ah_delta>${fmt(it, 3)}</nd:bms_consumed_ah_delta>")
        }
        trip.summary.note?.trim()?.takeIf { it.isNotEmpty() }?.let {
            metaExt.add("      <nd:note>${xmlEscape(it)}</nd:note>")
        }
        if (metaExt.isNotEmpty()) {
            sb.append("    <extensions>\n")
            for (line in metaExt) sb.append(line).append('\n')
            sb.append("    </extensions>\n")
        }
        sb.append("  </metadata>\n")
        sb.append("  <trk>\n")
        sb.append("    <name>").append(name).append("</name>\n")
        val segments = trip.segmentedTrackPoints().flatMap { seg ->
            TripGeoMath.splitIntoValidCoordinateSegments(seg)
        }
        if (segments.isEmpty()) {
            sb.append("    <trkseg>\n")
            sb.append("    </trkseg>\n")
        } else {
            for (segment in segments) {
                sb.append("    <trkseg>\n")
                for (pt in segment) {
                    sb.append("      <trkpt lat=\"").append(fmt(pt.latitude, 6))
                        .append("\" lon=\"").append(fmt(pt.longitude, 6)).append("\">\n")
                    if (pt.altitudeMeters.isFinite()) {
                        sb.append("        <ele>").append(fmt(pt.altitudeMeters, 1)).append("</ele>\n")
                    }
                    sb.append("        <time>").append(iso8601UTC(pt.timestamp)).append("</time>\n")
                    val extLines = ArrayList<String>(7)
                    pt.validSpeedKmh?.let {
                        extLines.add("          <nd:speed_kmh>${fmt(it, 2)}</nd:speed_kmh>")
                    }
                    pt.powerWatts?.takeIf { it.isFinite() }?.let {
                        extLines.add("          <nd:power_w>${fmt(it, 1)}</nd:power_w>")
                    }
                    pt.cellDeltaMv?.takeIf { it >= 0 }?.let {
                        extLines.add("          <nd:cell_delta_mv>$it</nd:cell_delta_mv>")
                    }
                    pt.voltageV?.takeIf { it.isFinite() }?.let {
                        extLines.add("          <nd:voltage_v>${fmt(it, 2)}</nd:voltage_v>")
                    }
                    pt.currentA?.takeIf { it.isFinite() }?.let {
                        extLines.add("          <nd:current_a>${fmt(it, 2)}</nd:current_a>")
                    }
                    pt.socPercent?.let {
                        extLines.add("          <nd:soc_pct>$it</nd:soc_pct>")
                    }
                    pt.gearRaw?.let {
                        extLines.add("          <nd:gear_raw>$it</nd:gear_raw>")
                    }
                    if (extLines.isNotEmpty()) {
                        sb.append("        <extensions>\n")
                        for (line in extLines) sb.append(line).append('\n')
                        sb.append("        </extensions>\n")
                    }
                    sb.append("      </trkpt>\n")
                }
                sb.append("    </trkseg>\n")
            }
        }
        sb.append("  </trk>\n")
        sb.append("</gpx>\n")
        return sb.toString()
    }

    fun makeCSV(trip: RecordedTrip, includeExtendedV2Columns: Boolean = false): String {
        val sb = StringBuilder(trip.trackPoints.size * 112 + 128)
        if (includeExtendedV2Columns) {
            sb.append("timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv,voltage_v,current_a,soc_pct,gear_raw\n")
        } else {
            sb.append("timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv\n")
        }

        for (pt in trip.trackPoints) {
            if (!TripGeoMath.isValidCoordinate(pt.latitude, pt.longitude)) continue
            val iso = iso8601UTC(pt.timestamp)
            val unix = if (pt.timestamp.isFinite()) fmt(pt.timestamp, 3) else "0.000"
            val lat = fmt(pt.latitude, 6)
            val lon = fmt(pt.longitude, 6)
            val alt = if (pt.altitudeMeters.isFinite()) fmt(pt.altitudeMeters, 1) else ""
            val spd = pt.validSpeedKmh?.let { fmt(it, 2) } ?: ""
            val pwr = pt.powerWatts?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: ""
            val dmv = pt.cellDeltaMv?.let { max(0, it).toString() } ?: ""
            sb.append(iso).append(',')
                .append(unix).append(',')
                .append(lat).append(',')
                .append(lon).append(',')
                .append(alt).append(',')
                .append(spd).append(',')
                .append(pwr).append(',')
                .append(dmv)
            if (includeExtendedV2Columns) {
                val volt = pt.voltageV?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: ""
                val curr = pt.currentA?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: ""
                val soc = pt.socPercent?.toString() ?: ""
                val gear = pt.gearRaw?.toString() ?: ""
                sb.append(',').append(volt)
                    .append(',').append(curr)
                    .append(',').append(soc)
                    .append(',').append(gear)
            }
            sb.append('\n')
        }
        return sb.toString()
    }

    /**
     * F06: Fail-closed privacy-masked GPX 1.1 export.
     * - Fails closed when [policy.isStorageHealthy] is false or when masking removes all valid segments.
     * - Emits each surviving contiguous segment as an independent `<trkseg>` (zero chords across privacy circles).
     * - Adds `<nd:privacy_masked>true</nd:privacy_masked>` in metadata extensions when masking is active,
     *   never leaking privacy zone names or coordinates.
     */
    fun exportMaskedGPXResult(
        trip: RecordedTrip,
        policy: com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy,
        title: String? = null
    ): Result<String> {
        if (!policy.isStorageHealthy) {
            return Result.failure(
                com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.StorageUnavailable(
                    policy.storageFailureReason ?: "隐私区存储不可用"
                )
            )
        }
        // F06: Compute whole-trip fixed start/end 300m circles ONCE across the entire trip's valid points
        // so that segment 2 passing within 50m of segment 1's start point is strictly masked even if >300m
        // from segment 2's own endpoints.
        val wholeTripValidPoints = trip.trackPoints.filter {
            TripGeoMath.isValidCoordinate(it.latitude, it.longitude)
        }
        val fixedEndpointZones = mutableListOf<com.zyfzsi.ninebotdash.core.custom.PrivacyZone>()
        val appliedWholeStartEnd = policy.maskStartEndRegion && wholeTripValidPoints.isNotEmpty()
        if (appliedWholeStartEnd) {
            val firstPt = wholeTripValidPoints.first()
            val lastPt = wholeTripValidPoints.last()
            fixedEndpointZones.add(
                com.zyfzsi.ninebotdash.core.custom.PrivacyZone(
                    id = "__trip_start_mask__",
                    name = "start",
                    centerLatitude = firstPt.latitude,
                    centerLongitude = firstPt.longitude,
                    radiusMeters = policy.startEndRadiusMeters,
                    isEnabled = true
                )
            )
            fixedEndpointZones.add(
                com.zyfzsi.ninebotdash.core.custom.PrivacyZone(
                    id = "__trip_end_mask__",
                    name = "end",
                    centerLatitude = lastPt.latitude,
                    centerLongitude = lastPt.longitude,
                    radiusMeters = policy.startEndRadiusMeters,
                    isEnabled = true
                )
            )
        }
        val perSegmentPolicy = policy.copy(
            maskStartEndRegion = false,
            customZones = policy.customZones + fixedEndpointZones
        )
        val rawSegments = trip.segmentedTrackPoints()
        val allMaskedSegments = mutableListOf<List<TripTrackPoint>>()
        var totalValid = 0
        var surviving = 0
        var blocked = false
        val activeUserZoneCount = policy.activeCustomZones.size
        for (seg in rawSegments) {
            val m = com.zyfzsi.ninebotdash.core.custom.RideSharePrivacyHelper.maskedSegmentsGeneric(
                points = seg,
                latitudeSelector = { it.latitude },
                longitudeSelector = { it.longitude },
                policy = perSegmentPolicy
            )
            if (m.blockedByStorageFailure) {
                blocked = true
                break
            }
            totalValid += m.totalValidPointCount
            surviving += m.survivingPointCount
            allMaskedSegments.addAll(m.segments)
        }
        if (blocked) {
            return Result.failure(
                com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.StorageUnavailable(
                    policy.storageFailureReason ?: "隐私区存储不可用"
                )
            )
        }
        if (totalValid == 0) {
            return Result.failure(com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.NoValidTrackPoints)
        }
        if (surviving == 0 || allMaskedSegments.isEmpty()) {
            return Result.failure(com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.EntireRouteHidden)
        }
        val masked = com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedTrackResult(
            segments = allMaskedSegments,
            removedPointCount = max(0, totalValid - surviving),
            totalValidPointCount = totalValid,
            appliedStartEndMask = appliedWholeStartEnd,
            appliedCustomZoneCount = activeUserZoneCount,
            blockedByStorageFailure = false
        )

        val name = xmlEscape(title ?: "九号骑行记录 ${fmt(trip.summary.distanceKm, 2)} km")
        val avgWhText = trip.summary.avgWhPerKm?.takeIf { it.isFinite() }?.let { "${fmt(it, 1)} Wh/km" } ?: "--"
        val desc = xmlEscape(
            "里程 ${fmt(trip.summary.distanceKm, 2)} km · 均速 ${fmt(trip.summary.avgSpeedKmh, 1)} km/h · 极速 ${fmt(trip.summary.maxSpeedKmh, 1)} km/h · 能耗 $avgWhText"
        )

        val sb = StringBuilder(masked.survivingPointCount * 220 + 512)
        sb.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n")
        sb.append("<gpx version=\"1.1\" creator=\"NinebotDash9hao\" xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:nd=\"https://github.com/qbqb14159/NinebotDash9hao/gpx/1\">\n")
        sb.append("  <metadata>\n")
        sb.append("    <name>").append(name).append("</name>\n")
        sb.append("    <desc>").append(desc).append("</desc>\n")
        sb.append("    <time>").append(iso8601UTC(trip.summary.startedAt)).append("</time>\n")
        val metaExt = mutableListOf<String>()
        if (policy.hasActiveMasking) {
            metaExt.add("      <nd:privacy_masked>true</nd:privacy_masked>")
        }
        trip.summary.movingDurationSec?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:moving_duration_sec>${fmt(it, 1)}</nd:moving_duration_sec>")
        }
        trip.summary.movingAvgSpeedKmh?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:moving_avg_speed_kmh>${fmt(it, 2)}</nd:moving_avg_speed_kmh>")
        }
        trip.summary.elevationGainMeters?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:elevation_gain_m>${fmt(it, 1)}</nd:elevation_gain_m>")
        }
        trip.summary.elevationLossMeters?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:elevation_loss_m>${fmt(it, 1)}</nd:elevation_loss_m>")
        }
        trip.summary.startSocPercent?.let {
            metaExt.add("      <nd:start_soc_pct>$it</nd:start_soc_pct>")
        }
        trip.summary.endSocPercent?.let {
            metaExt.add("      <nd:end_soc_pct>$it</nd:end_soc_pct>")
        }
        trip.summary.bmsConsumedAhDelta?.takeIf { it.isFinite() }?.let {
            metaExt.add("      <nd:bms_consumed_ah_delta>${fmt(it, 3)}</nd:bms_consumed_ah_delta>")
        }
        // F06: Public masked GPX export MUST NEVER include free-text `note` (may contain home/work address).
        if (metaExt.isNotEmpty()) {
            sb.append("    <extensions>\n")
            for (line in metaExt) sb.append(line).append('\n')
            sb.append("    </extensions>\n")
        }
        sb.append("  </metadata>\n")
        sb.append("  <trk>\n")
        sb.append("    <name>").append(name).append("</name>\n")
        for (segment in masked.segments) {
            sb.append("    <trkseg>\n")
            for (pt in segment) {
                sb.append("      <trkpt lat=\"").append(fmt(pt.latitude, 6))
                    .append("\" lon=\"").append(fmt(pt.longitude, 6)).append("\">\n")
                if (pt.altitudeMeters.isFinite()) {
                    sb.append("        <ele>").append(fmt(pt.altitudeMeters, 1)).append("</ele>\n")
                }
                sb.append("        <time>").append(iso8601UTC(pt.timestamp)).append("</time>\n")
                val extLines = ArrayList<String>(7)
                pt.validSpeedKmh?.let {
                    extLines.add("          <nd:speed_kmh>${fmt(it, 2)}</nd:speed_kmh>")
                }
                pt.powerWatts?.takeIf { it.isFinite() }?.let {
                    extLines.add("          <nd:power_w>${fmt(it, 1)}</nd:power_w>")
                }
                pt.cellDeltaMv?.takeIf { it >= 0 }?.let {
                    extLines.add("          <nd:cell_delta_mv>$it</nd:cell_delta_mv>")
                }
                pt.voltageV?.takeIf { it.isFinite() }?.let {
                    extLines.add("          <nd:voltage_v>${fmt(it, 2)}</nd:voltage_v>")
                }
                pt.currentA?.takeIf { it.isFinite() }?.let {
                    extLines.add("          <nd:current_a>${fmt(it, 2)}</nd:current_a>")
                }
                pt.socPercent?.let {
                    extLines.add("          <nd:soc_pct>$it</nd:soc_pct>")
                }
                pt.gearRaw?.let {
                    extLines.add("          <nd:gear_raw>$it</nd:gear_raw>")
                }
                if (extLines.isNotEmpty()) {
                    sb.append("        <extensions>\n")
                    for (line in extLines) sb.append(line).append('\n')
                    sb.append("        </extensions>\n")
                }
                sb.append("      </trkpt>\n")
            }
            sb.append("    </trkseg>\n")
        }
        sb.append("  </trk>\n")
        sb.append("</gpx>\n")
        return Result.success(sb.toString())
    }

    /**
     * F06: Fail-closed privacy-masked CSV export with `segment_index` column so masked gaps are explicit.
     */
    fun exportMaskedCSVResult(
        trip: RecordedTrip,
        policy: com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy,
        includeExtendedV2Columns: Boolean = false
    ): Result<String> {
        if (!policy.isStorageHealthy) {
            return Result.failure(
                com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.StorageUnavailable(
                    policy.storageFailureReason ?: "隐私区存储不可用"
                )
            )
        }
        // F06: Apply whole-trip fixed start/end 300m circles across ALL segments so multi-segment CSV
        // never leaks the original trip's start/end through another segment passing nearby.
        val wholeTripValidPoints = trip.trackPoints.filter {
            TripGeoMath.isValidCoordinate(it.latitude, it.longitude)
        }
        val fixedEndpointZones = mutableListOf<com.zyfzsi.ninebotdash.core.custom.PrivacyZone>()
        if (policy.maskStartEndRegion && wholeTripValidPoints.isNotEmpty()) {
            val firstPt = wholeTripValidPoints.first()
            val lastPt = wholeTripValidPoints.last()
            fixedEndpointZones.add(
                com.zyfzsi.ninebotdash.core.custom.PrivacyZone(
                    id = "__trip_start_mask__",
                    name = "start",
                    centerLatitude = firstPt.latitude,
                    centerLongitude = firstPt.longitude,
                    radiusMeters = policy.startEndRadiusMeters,
                    isEnabled = true
                )
            )
            fixedEndpointZones.add(
                com.zyfzsi.ninebotdash.core.custom.PrivacyZone(
                    id = "__trip_end_mask__",
                    name = "end",
                    centerLatitude = lastPt.latitude,
                    centerLongitude = lastPt.longitude,
                    radiusMeters = policy.startEndRadiusMeters,
                    isEnabled = true
                )
            )
        }
        val perSegmentPolicy = policy.copy(
            maskStartEndRegion = false,
            customZones = policy.customZones + fixedEndpointZones
        )
        val rawSegments = trip.segmentedTrackPoints()
        val maskedSegments = mutableListOf<List<TripTrackPoint>>()
        var totalValid = 0
        var surviving = 0
        var blocked = false
        for (seg in rawSegments) {
            val m = com.zyfzsi.ninebotdash.core.custom.RideSharePrivacyHelper.maskedSegmentsGeneric(
                points = seg,
                latitudeSelector = { it.latitude },
                longitudeSelector = { it.longitude },
                policy = perSegmentPolicy
            )
            if (m.blockedByStorageFailure) {
                blocked = true
                break
            }
            totalValid += m.totalValidPointCount
            surviving += m.survivingPointCount
            maskedSegments.addAll(m.segments)
        }
        if (blocked) {
            return Result.failure(
                com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.StorageUnavailable(
                    policy.storageFailureReason ?: "隐私区存储不可用"
                )
            )
        }
        if (totalValid == 0) {
            return Result.failure(com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.NoValidTrackPoints)
        }
        if (surviving == 0 || maskedSegments.isEmpty()) {
            return Result.failure(com.zyfzsi.ninebotdash.core.custom.PrivacyMaskedExportError.EntireRouteHidden)
        }

        val sb = StringBuilder(surviving * 120 + 160)
        if (includeExtendedV2Columns) {
            sb.append("segment_index,timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv,voltage_v,current_a,soc_pct,gear_raw\n")
        } else {
            sb.append("segment_index,timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv\n")
        }
        maskedSegments.forEachIndexed { segIdx, segment ->
            val segNumber = segIdx + 1
            for (pt in segment) {
                val iso = iso8601UTC(pt.timestamp)
                val unix = if (pt.timestamp.isFinite()) fmt(pt.timestamp, 3) else "0.000"
                val lat = fmt(pt.latitude, 6)
                val lon = fmt(pt.longitude, 6)
                val alt = if (pt.altitudeMeters.isFinite()) fmt(pt.altitudeMeters, 1) else ""
                val spd = pt.validSpeedKmh?.let { fmt(it, 2) } ?: ""
                val pwr = pt.powerWatts?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: ""
                val dmv = pt.cellDeltaMv?.let { max(0, it).toString() } ?: ""
                sb.append(segNumber).append(',')
                    .append(iso).append(',')
                    .append(unix).append(',')
                    .append(lat).append(',')
                    .append(lon).append(',')
                    .append(alt).append(',')
                    .append(spd).append(',')
                    .append(pwr).append(',')
                    .append(dmv)
                if (includeExtendedV2Columns) {
                    val volt = pt.voltageV?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: ""
                    val curr = pt.currentA?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: ""
                    val soc = pt.socPercent?.toString() ?: ""
                    val gear = pt.gearRaw?.toString() ?: ""
                    sb.append(',').append(volt)
                        .append(',').append(curr)
                        .append(',').append(soc)
                        .append(',').append(gear)
                }
                sb.append('\n')
            }
        }
        return Result.success(sb.toString())
    }

    fun makeSummaryCSV(trip: RecordedTrip): String {
        val s = trip.summary
        val header = "session_id,started_iso,ended_iso,distance_km,duration_sec,moving_duration_sec,avg_speed_kmh,moving_avg_speed_kmh,max_speed_kmh,consumed_wh,regen_wh,avg_wh_per_km,elevation_gain_m,elevation_loss_m,start_soc_pct,end_soc_pct,start_voltage_v,end_voltage_v,peak_discharge_a,peak_charge_a,min_front_tire_bar,min_rear_tire_bar,bms_consumed_ah_delta,weather,ambient_temp_c,note"
        val cols = listOf(
            s.id,
            iso8601UTC(s.startedAt),
            iso8601UTC(s.endedAt),
            fmt(s.distanceKm, 3),
            fmt(s.durationSec, 1),
            s.movingDurationSec?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: "",
            fmt(s.avgSpeedKmh, 2),
            s.movingAvgSpeedKmh?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: "",
            fmt(s.maxSpeedKmh, 2),
            fmt(s.consumedWh, 2),
            fmt(s.regenWh, 2),
            s.avgWhPerKm?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: "",
            s.elevationGainMeters?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: "",
            s.elevationLossMeters?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: "",
            s.startSocPercent?.toString() ?: "",
            s.endSocPercent?.toString() ?: "",
            s.startVoltageV?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: "",
            s.endVoltageV?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: "",
            s.peakDischargeCurrentA?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: "",
            s.peakChargeCurrentA?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: "",
            s.minFrontTireBar?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: "",
            s.minRearTireBar?.takeIf { it.isFinite() }?.let { fmt(it, 2) } ?: "",
            s.bmsConsumedAhDelta?.takeIf { it.isFinite() }?.let { fmt(it, 3) } ?: "",
            (s.weatherText ?: "").replace(',', ' '),
            s.ambientTempC?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: "",
            (s.note ?: "").replace(',', ' ').replace('\n', ' ')
        )
        return header + "\n" + cols.joinToString(",") + "\n"
    }
}

/** Structured persistence error with clear Chinese user-facing messages (1:1 port of iOS `TripPersistenceError`). */
sealed class TripPersistenceError(
    val userFacingMessage: String,
    val underlyingMessage: String? = null
) : Exception(userFacingMessage) {

    data class OutOfSpace(val detail: String? = null) : TripPersistenceError(
        userFacingMessage = "设备存储空间不足，行程暂存于待重试队列，清理空间后可重试保存",
        underlyingMessage = detail
    )

    data class PermissionDenied(val detail: String? = null) : TripPersistenceError(
        userFacingMessage = "存储权限或系统文件保护受限，暂时无法写入行程文件，请解锁设备后重试",
        underlyingMessage = detail
    )

    data class EncodingFailed(val detail: String? = null) : TripPersistenceError(
        userFacingMessage = "行程数据编码失败，已保留原始记录供重试",
        underlyingMessage = detail
    )

    data class CorruptedFile(val fileName: String, val reason: String) : TripPersistenceError(
        userFacingMessage = "检测到损坏的行程文件（$fileName），已移入隔离区保留",
        underlyingMessage = reason
    )

    data class IOFailed(val detail: String) : TripPersistenceError(
        userFacingMessage = if (detail.isEmpty()) "行程文件写入失败，已保留副本供重试" else "行程文件读写失败：$detail",
        underlyingMessage = detail
    )

    companion object {
        // POSIX errno constants (Linux / Android Bionic).
        private const val ERRNO_EPERM = 1
        private const val ERRNO_ENOENT = 2
        private const val ERRNO_EIO = 5
        private const val ERRNO_EACCES = 13
        private const val ERRNO_EISDIR = 21
        private const val ERRNO_ENOSPC = 28
        private const val ERRNO_EROFS = 30
        private const val ERRNO_EDQUOT = 122

        private val NON_ENOENT_ERRNO_TOKEN_REGEX =
            Regex("""\b(eacces|eperm|erofs|eio|enospc|edquot|eisdir)\b""")
        private val PERMISSION_ERRNO_TOKEN_REGEX =
            Regex("""\b(eacces|eperm|erofs)\b""")
        private val OUT_OF_SPACE_ERRNO_TOKEN_REGEX =
            Regex("""\b(enospc|edquot)\b""")
        private val ENOENT_TOKEN_REGEX =
            Regex("""\benoent\b""")

        private val NON_ENOENT_MESSAGE_PHRASES = listOf(
            "permission denied",
            "access denied",
            "operation not permitted",
            "input/output error",
            "no space left",
            "disk full",
            "not enough space",
            "read-only file system",
            "is a directory"
        )

        /**
         * Safely extracts POSIX `errno` from `android.system.ErrnoException` (or any exception
         * exposing an integer `errno` field) via reflection without hard-linking Android runtime
         * classes so pure JVM unit tests remain portable.
         */
        internal fun extractErrno(error: Throwable): Int? {
            val cls = error.javaClass
            if (cls.name != "android.system.ErrnoException" && cls.simpleName != "ErrnoException") {
                return null
            }
            return runCatching {
                val field = cls.getField("errno")
                field.getInt(error)
            }.getOrNull()
        }

        private fun collectCauseChain(root: Throwable): List<Throwable> {
            val chain = ArrayList<Throwable>(4)
            val seen = java.util.IdentityHashMap<Throwable, Boolean>()
            var current: Throwable? = root
            while (current != null && !seen.containsKey(current) && chain.size < 16) {
                seen[current] = true
                chain.add(current)
                current = current.cause
            }
            return chain
        }

        fun classify(error: Throwable): TripPersistenceError {
            if (error is TripPersistenceError) return error
            val chain = collectCauseChain(error)
            for (node in chain) {
                if (node is TripPersistenceError) return node
                val errno = extractErrno(node)
                val msg = node.message.orEmpty()
                val lower = msg.lowercase(Locale.US)
                if (node is AccessDeniedException ||
                    node is SecurityException ||
                    errno == ERRNO_EACCES ||
                    errno == ERRNO_EPERM ||
                    errno == ERRNO_EROFS ||
                    lower.contains("permission denied") ||
                    lower.contains("access denied") ||
                    lower.contains("operation not permitted") ||
                    lower.contains("read-only file system") ||
                    PERMISSION_ERRNO_TOKEN_REGEX.containsMatchIn(lower)
                ) {
                    return PermissionDenied(msg.ifEmpty { node.javaClass.simpleName })
                }
                if (errno == ERRNO_ENOSPC ||
                    errno == ERRNO_EDQUOT ||
                    lower.contains("no space left") ||
                    lower.contains("disk full") ||
                    lower.contains("not enough space") ||
                    OUT_OF_SPACE_ERRNO_TOKEN_REGEX.containsMatchIn(lower)
                ) {
                    return OutOfSpace(msg.ifEmpty { node.javaClass.simpleName })
                }
            }
            val topMsg = error.message.orEmpty()
            return IOFailed(topMsg.ifEmpty { error.javaClass.simpleName })
        }

        /**
         * Returns `true` strictly when the error is confirmed to represent a missing file/directory
         * (`ENOENT` / `NoSuchFileException`).
         *
         * On Android/Java, `FileInputStream` throws `FileNotFoundException` for `EACCES`, `EPERM`,
         * `EIO`, `EISDIR`, `EROFS`, etc. Therefore:
         * 1. Any permission / I/O / space / directory error anywhere in the `cause` chain ALWAYS
         *    returns `false`.
         * 2. Returns `true` ONLY when explicit `ENOENT` evidence exists (`NoSuchFileException`,
         *    `ErrnoException(ENOENT)`, or `ENOENT` / `No such file` message).
         * 3. Unknown/ambiguous `FileNotFoundException` without `ENOENT` evidence conservatively
         *    returns `false` (treated as `IOFailure` to preserve data).
         */
        fun isFileNotFoundError(error: Throwable): Boolean {
            val chain = collectCauseChain(error)

            // Pass 1: Reject immediately if ANY node in the cause chain indicates permission,
            // I/O, disk-full, read-only, or directory error.
            for (node in chain) {
                if (node is AccessDeniedException || node is SecurityException) {
                    return false
                }
                val errno = extractErrno(node)
                if (errno != null && errno != ERRNO_ENOENT) {
                    return false
                }
                val lower = node.message.orEmpty().lowercase(Locale.US)
                if (NON_ENOENT_ERRNO_TOKEN_REGEX.containsMatchIn(lower) ||
                    NON_ENOENT_MESSAGE_PHRASES.any { phrase -> lower.contains(phrase) }
                ) {
                    return false
                }
            }

            // Pass 2: Return true ONLY with explicit ENOENT confirmation.
            for (node in chain) {
                if (node is NoSuchFileException) {
                    return true
                }
                if (extractErrno(node) == ERRNO_ENOENT) {
                    return true
                }
                val lower = node.message.orEmpty().lowercase(Locale.US)
                if (ENOENT_TOKEN_REGEX.containsMatchIn(lower) ||
                    lower.contains("no such file or directory") ||
                    lower.contains("no such file") ||
                    lower.contains("no such directory")
                ) {
                    return true
                }
            }

            // Pass 3: Unknown / ambiguous FileNotFoundException -> conservative false.
            return false
        }
    }
}

/**
 * Strict classification of reading & validating a persisted trip/draft artifact.
 * Explicitly separates missing files, transient/hardware I/O failures, and truly corrupted content.
 */
sealed class TripFileReadOutcome<out T> {
    data class Valid<T>(val value: T) : TripFileReadOutcome<T>()
    data object NotFound : TripFileReadOutcome<Nothing>()
    data class Corrupted(val reason: String) : TripFileReadOutcome<Nothing>()
    data class IOFailure(val error: TripPersistenceError) : TripFileReadOutcome<Nothing>()
}

/**
 * Three-state existence probe outcome for data-protection critical paths.
 * Unlike `File.exists()` / `Files.exists()` (which silently collapse `EACCES`/`EIO` into `false`),
 * this explicitly distinguishes confirmed `ENOENT` from permission/I/O failures.
 */
sealed class FileExistenceOutcome {
    data object Exists : FileExistenceOutcome()
    data object NotFound : FileExistenceOutcome()
    data class IOFailure(val error: TripPersistenceError) : FileExistenceOutcome()
}

/** Injectable filesystem abstraction for deterministic fault injection and atomic/fsync persistence. */
interface TripFileSystem {
    @Throws(IOException::class)
    fun createDirectory(dir: File, fileProtection: Boolean)

    @Throws(IOException::class)
    fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean)

    @Throws(IOException::class)
    fun appendAndSync(data: ByteArray, to: File, fileProtection: Boolean)

    @Throws(IOException::class)
    fun truncateFile(file: File, toLength: Long)

    @Throws(IOException::class)
    fun readData(from: File): ByteArray

    @Throws(IOException::class)
    fun contentsOfDirectory(dir: File): List<File>

    fun probeFileExistence(file: File): FileExistenceOutcome

    fun fileExists(file: File): Boolean = probeFileExistence(file) == FileExistenceOutcome.Exists

    @Throws(IOException::class)
    fun removeItem(file: File)

    @Throws(IOException::class)
    fun moveItem(from: File, to: File)
}

/**
 * Default Android/JVM filesystem implementation (API 26+ `java.nio.file.Files`) with fsync +
 * atomic temp-file replace. Preserves genuine underlying OS/NIO exceptions (`NoSuchFileException`,
 * `AccessDeniedException`, `NotDirectoryException`, `FileSystemException`, `IOException`) without
 * pre-checking `File.exists()` or synthesizing `ENOENT`.
 */
class DefaultTripFileSystem : TripFileSystem {
    override fun createDirectory(dir: File, fileProtection: Boolean) {
        Files.createDirectories(dir.toPath())
    }

    override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
        val parent = to.parentFile ?: throw IOException("Missing parent directory for ${to.absolutePath}")
        Files.createDirectories(parent.toPath())
        val tmp = File(parent, ".${to.name}.tmp.${UUID.randomUUID().toString().take(8)}")
        try {
            FileOutputStream(tmp).use { fos ->
                fos.write(data)
                fos.flush()
                fos.fd.sync()
            }
            try {
                Files.move(
                    tmp.toPath(),
                    to.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE
                )
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(tmp.toPath(), to.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
        } catch (t: Throwable) {
            runCatching { Files.deleteIfExists(tmp.toPath()) }
            if (t is IOException) throw t
            throw IOException(t.message ?: "Atomic write failed", t)
        }
    }

    override fun appendAndSync(data: ByteArray, to: File, fileProtection: Boolean) {
        FileChannel.open(
            to.toPath(),
            StandardOpenOption.CREATE,
            StandardOpenOption.WRITE,
            StandardOpenOption.APPEND
        ).use { channel ->
            val buf = ByteBuffer.wrap(data)
            while (buf.hasRemaining()) {
                channel.write(buf)
            }
            channel.force(true)
        }
    }

    override fun truncateFile(file: File, toLength: Long) {
        FileChannel.open(file.toPath(), StandardOpenOption.WRITE).use { channel ->
            channel.truncate(toLength)
            channel.force(true)
        }
    }

    override fun readData(from: File): ByteArray {
        return Files.readAllBytes(from.toPath())
    }

    override fun contentsOfDirectory(dir: File): List<File> {
        val result = ArrayList<File>()
        Files.newDirectoryStream(dir.toPath()).use { stream ->
            for (entry in stream) {
                val file = entry.toFile()
                if (!file.name.startsWith(".")) {
                    result.add(file)
                }
            }
        }
        return result
    }

    override fun probeFileExistence(file: File): FileExistenceOutcome {
        return try {
            Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            FileExistenceOutcome.Exists
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                FileExistenceOutcome.NotFound
            } else {
                FileExistenceOutcome.IOFailure(TripPersistenceError.classify(t))
            }
        }
    }

    override fun removeItem(file: File) {
        removeRecursively(file.toPath())
    }

    private fun removeRecursively(target: Path) {
        val attrs = Files.readAttributes(target, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        if (attrs.isDirectory) {
            Files.newDirectoryStream(target).use { stream ->
                for (child in stream) {
                    removeRecursively(child)
                }
            }
        }
        Files.delete(target)
    }

    override fun moveItem(from: File, to: File) {
        Files.move(from.toPath(), to.toPath(), StandardCopyOption.REPLACE_EXISTING)
    }
}

/** Diagnostic scan result for formal `trip_*.json` files under `CustomTrips/`. */
data class FormalTripScanResult(
    val validBySessionId: Map<String, ValidEntry>,
    val corruptedFiles: List<CorruptedEntry>,
    val ioFailures: List<IOFailureEntry> = emptyList()
) {
    data class ValidEntry(
        val trip: RecordedTrip,
        val file: File
    )

    data class CorruptedEntry(
        val file: File,
        val sessionIdPrefixHint: String?,
        val reason: String
    )

    data class IOFailureEntry(
        val file: File,
        val sessionIdPrefixHint: String? = null,
        val error: TripPersistenceError
    )
}

/** Atomic snapshot pairing a formal trip scan with per-session mutation revisions for CAS sync write-back. */
data class FormalTripScanSnapshot(
    val scan: FormalTripScanResult,
    val globalRevision: Long,
    val sessionRevisions: Map<String, Long>
) {
    fun sessionRevision(sessionId: String): Long = sessionRevisions[sessionId] ?: 0L
}

/** Result of a compare-and-swap (CAS) local store mutation initiated by cloud sync. */
enum class SyncStoreWriteOutcome {
    APPLIED,
    SKIPPED_CONCURRENT_MUTATION,
    SKIPPED_LOCAL_NEWER,
    SKIPPED_LOCAL_CORRUPTED
}

/** F07 R2/R3: Structured error for lock-protected full-local-digest conditional trip mutations. */
sealed class ConditionalTripWriteError(message: String) : Exception(message) {
    data class AlreadyExists(val tripId: String) : ConditionalTripWriteError("行程已存在：$tripId")
    data class NotFound(val tripId: String) : ConditionalTripWriteError("行程不存在：$tripId")
    data class DigestMismatch(val expected: String, val actual: String) :
        ConditionalTripWriteError("本地行程内容已变化（预期摘要 $expected，实际 $actual）")
    data class Corrupted(val reason: String) : ConditionalTripWriteError("本地行程文件已损坏：$reason")
    data class IOFailure(val error: TripPersistenceError) : ConditionalTripWriteError(error.userFacingMessage)
}

/**
 * Per-trip JSON file store for the Riding Blackbox (#6).
 * Pure Kotlin JSON codec (zero `org.json` dependency so JVM unit tests run reliably).
 * 1:1 port of iOS `TripRecorderStore` (Stage 2A Rev 5 Follow-up + Rev 2 CAS + F07 R1/R2/R3).
 */
class TripRecorderStore(
    val storageDir: File,
    minimumDistanceKm: Double = DEFAULT_MINIMUM_DISTANCE_KM,
    val underlyingFileSystem: TripFileSystem = DefaultTripFileSystem()
) {
    private val lock = Any()
    private val minDistanceKm: Double = max(0.0, minimumDistanceKm)
    private val fileSystem: TripFileSystem get() = underlyingFileSystem
    private var mutationRevision: Long = 0L
    private val sessionMutationRevision = HashMap<String, Long>()
    /** F07 R1: Tracks legacy duplicate paths whose cleanup failed after canonical v2 write succeeded. */
    private val pendingLegacyCleanupByTripId = HashMap<String, MutableSet<String>>()

    @Volatile
    var onTripSaved: ((RecordedTrip) -> Unit)? = null

    @Volatile
    var onTripDeleted: ((String) -> Unit)? = null

    val quarantineDir: File get() = File(storageDir, "Quarantine")

    fun pendingLegacyCleanupPaths(tripId: String): Set<String> = synchronized(lock) {
        pendingLegacyCleanupByTripId[tripId]?.toSet() ?: emptySet()
    }

    /** Retries cleaning up any previously failed legacy duplicate files for [tripId] (or all trips when null). */
    fun retryPendingLegacyCleanup(tripId: String? = null): Int = synchronized(lock) {
        val targetIds = if (tripId != null) listOf(tripId) else pendingLegacyCleanupByTripId.keys.toList()
        var cleaned = 0
        for (sid in targetIds) {
            val canonicalFile = canonicalV2FileLocked(sid)
            if (fileSystem.probeFileExistence(canonicalFile) != FileExistenceOutcome.Exists) continue
            val paths = pendingLegacyCleanupByTripId[sid] ?: continue
            val remaining = HashSet<String>()
            for (path in paths) {
                val legacyFile = File(path)
                if (legacyFile.name == canonicalFile.name) continue
                val belongsToSid = try {
                    val raw = fileSystem.readData(legacyFile)
                    decodeSummaryHeader(raw)?.id == sid || decodeValidTrip(raw)?.id == sid
                } catch (t: Throwable) {
                    if (TripPersistenceError.isFileNotFoundError(t)) {
                        cleaned += 1
                        continue
                    }
                    remaining.add(path)
                    continue
                }
                if (!belongsToSid) continue
                try {
                    fileSystem.removeItem(legacyFile)
                    cleaned += 1
                } catch (t: Throwable) {
                    if (TripPersistenceError.isFileNotFoundError(t)) {
                        cleaned += 1
                    } else {
                        remaining.add(path)
                    }
                }
            }
            if (remaining.isEmpty()) {
                pendingLegacyCleanupByTripId.remove(sid)
            } else {
                pendingLegacyCleanupByTripId[sid] = remaining
            }
        }
        cleaned
    }

    private fun bumpRevisionLocked(sessionId: String): Long {
        mutationRevision += 1L
        sessionMutationRevision[sessionId] = mutationRevision
        return mutationRevision
    }

    fun sessionRevision(sessionId: String): Long = synchronized(lock) {
        sessionMutationRevision[sessionId] ?: 0L
    }

    @Throws(TripPersistenceError::class)
    private fun saveLocked(trip: RecordedTrip): File {
        try {
            fileSystem.createDirectory(storageDir, fileProtection = true)
            val target = canonicalV2FileLocked(trip.id)
            val json = TripJsonCodec.encodeRecordedTrip(trip)
            fileSystem.writeAtomic(json.toByteArray(Charsets.UTF_8), target, fileProtection = true)
            bumpRevisionLocked(trip.id)
            cleanupLegacyDuplicatesLocked(trip.id, canonicalFile = target)
            return target
        } catch (t: Throwable) {
            throw TripPersistenceError.classify(t)
        }
    }

    private fun cleanupLegacyDuplicatesLocked(sessionId: String, canonicalFile: File) {
        val files = try {
            fileSystem.contentsOfDirectory(storageDir)
        } catch (_: Throwable) {
            return
        }
        val targetPrefix = sessionId.take(8)
        for (file in files) {
            if (!file.extension.equals("json", ignoreCase = true)) continue
            if (file.name == canonicalFile.name) continue
            val prefixHint = extractStandardSessionIdPrefix(file)
            if (prefixHint != null && prefixHint != targetPrefix && !file.name.contains(sessionId)) continue
            val data = try {
                fileSystem.readData(file)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    pendingLegacyCleanupByTripId.getOrPut(sessionId) { HashSet() }.add(file.absolutePath)
                }
                continue
            }
            val matchesTarget = decodeSummaryHeader(data)?.let { it.id == sessionId }
                ?: decodeValidTrip(data)?.let { it.id == sessionId }
                ?: false
            if (matchesTarget) {
                try {
                    fileSystem.removeItem(file)
                    pendingLegacyCleanupByTripId[sessionId]?.remove(file.absolutePath)
                } catch (t: Throwable) {
                    if (!TripPersistenceError.isFileNotFoundError(t)) {
                        pendingLegacyCleanupByTripId.getOrPut(sessionId) { HashSet() }.add(file.absolutePath)
                    }
                }
            }
        }
        if (pendingLegacyCleanupByTripId[sessionId]?.isEmpty() == true) {
            pendingLegacyCleanupByTripId.remove(sessionId)
        }
    }

    fun saveIfNotExists(
        trip: RecordedTrip,
        bypassMinimumDistance: Boolean = false,
        notifySyncHooks: Boolean = true
    ): Result<File> {
        if (!bypassMinimumDistance && trip.summary.distanceKm < minDistanceKm) {
            return Result.failure(ConditionalTripWriteError.IOFailure(TripPersistenceError.IOFailed("行程里程低于最小归档阈值")))
        }
        val savedResult = synchronized(lock) {
            when (val existing = findValidFormalTripLocked(trip.id)) {
                is TripFileReadOutcome.Valid -> return@synchronized Result.failure<File>(ConditionalTripWriteError.AlreadyExists(trip.id))
                is TripFileReadOutcome.Corrupted -> return@synchronized Result.failure<File>(ConditionalTripWriteError.Corrupted(existing.reason))
                is TripFileReadOutcome.IOFailure -> return@synchronized Result.failure<File>(ConditionalTripWriteError.IOFailure(existing.error))
                is TripFileReadOutcome.NotFound -> Unit
            }
            try {
                Result.success(saveLocked(trip))
            } catch (e: TripPersistenceError) {
                Result.failure(ConditionalTripWriteError.IOFailure(e))
            }
        }
        if (savedResult.isSuccess && notifySyncHooks) {
            onTripSaved?.invoke(trip)
        }
        return savedResult
    }

    fun saveIfMatchingLocalDigest(
        trip: RecordedTrip,
        expectedLocalDigest: String,
        bypassMinimumDistance: Boolean = false,
        notifySyncHooks: Boolean = true
    ): Result<File> {
        if (!bypassMinimumDistance && trip.summary.distanceKm < minDistanceKm) {
            return Result.failure(ConditionalTripWriteError.IOFailure(TripPersistenceError.IOFailed("行程里程低于最小归档阈值")))
        }
        val savedResult = synchronized(lock) {
            when (val existing = findValidFormalTripLocked(trip.id)) {
                is TripFileReadOutcome.NotFound -> return@synchronized Result.failure<File>(ConditionalTripWriteError.NotFound(trip.id))
                is TripFileReadOutcome.Corrupted -> return@synchronized Result.failure<File>(ConditionalTripWriteError.Corrupted(existing.reason))
                is TripFileReadOutcome.IOFailure -> return@synchronized Result.failure<File>(ConditionalTripWriteError.IOFailure(existing.error))
                is TripFileReadOutcome.Valid -> {
                    val actualDigest = localPersistenceDigestHexThrowing(existing.value)
                    if (actualDigest != expectedLocalDigest) {
                        return@synchronized Result.failure<File>(ConditionalTripWriteError.DigestMismatch(expectedLocalDigest, actualDigest))
                    }
                }
            }
            try {
                Result.success(saveLocked(trip))
            } catch (e: TripPersistenceError) {
                Result.failure(ConditionalTripWriteError.IOFailure(e))
            }
        }
        if (savedResult.isSuccess && notifySyncHooks) {
            onTripSaved?.invoke(trip)
        }
        return savedResult
    }

    fun deleteIfMatchingLocalDigest(
        tripId: String,
        expectedLocalDigest: String,
        notifySyncHooks: Boolean = false
    ): Result<Unit> {
        val deleteResult = synchronized(lock) {
            when (val existing = findValidFormalTripLocked(tripId)) {
                is TripFileReadOutcome.NotFound -> return@synchronized Result.success(Unit)
                is TripFileReadOutcome.Corrupted -> return@synchronized Result.failure<Unit>(ConditionalTripWriteError.Corrupted(existing.reason))
                is TripFileReadOutcome.IOFailure -> return@synchronized Result.failure<Unit>(ConditionalTripWriteError.IOFailure(existing.error))
                is TripFileReadOutcome.Valid -> {
                    val actualDigest = localPersistenceDigestHexThrowing(existing.value)
                    if (actualDigest != expectedLocalDigest) {
                        return@synchronized Result.failure<Unit>(ConditionalTripWriteError.DigestMismatch(expectedLocalDigest, actualDigest))
                    }
                }
            }
            try {
                deleteLocked(tripId)
                Result.success(Unit)
            } catch (e: TripPersistenceError) {
                Result.failure(ConditionalTripWriteError.IOFailure(e))
            }
        }
        if (deleteResult.isSuccess && notifySyncHooks) {
            onTripDeleted?.invoke(tripId)
        }
        return deleteResult
    }

    /** Persists a [RecordedTrip] atomically. Returns `null` if shorter than [minDistanceKm]. */
    @Throws(TripPersistenceError::class)
    fun save(
        trip: RecordedTrip,
        bypassMinimumDistance: Boolean = false,
        notifySyncHooks: Boolean = true
    ): File? {
        if (!bypassMinimumDistance && trip.summary.distanceKm < minDistanceKm) {
            return null
        }
        val savedFile = synchronized(lock) {
            saveLocked(trip)
        }
        if (notifySyncHooks) {
            onTripSaved?.invoke(trip)
        }
        return savedFile
    }

    /**
     * F07: Publishes committed trips to sync hooks (`onTripSaved`) strictly AFTER a restore
     * transaction has durably persisted `.committed` and released its restore lease.
     */
    fun notifySyncHooksForCommittedTrips(trips: List<RecordedTrip>) {
        val hook = onTripSaved ?: return
        for (trip in trips) {
            hook.invoke(trip)
        }
    }

    /**
     * Scans formal trip files and captures a consistent revision snapshot under [lock]
     * so [saveFromSyncIfUnchanged] and [deleteFromSyncIfUnchanged] can detect concurrent
     * local mutations without holding [lock] across remote I/O.
     */
    fun scanFormalTripFilesWithRevision(): FormalTripScanSnapshot = synchronized(lock) {
        val scan = scanFormalTripFilesLocked()
        val revisions = HashMap<String, Long>(sessionMutationRevision)
        for (sid in scan.validBySessionId.keys) {
            if (!revisions.containsKey(sid)) {
                revisions[sid] = 0L
            }
        }
        FormalTripScanSnapshot(
            scan = scan,
            globalRevision = mutationRevision,
            sessionRevisions = revisions
        )
    }

    /**
     * Atomic CAS write-back for cloud sync. Runs purely under [lock] with zero remote I/O.
     * Rejects stale sync writes if:
     * - [sessionMutationRevision] changed since scan,
     * - disk existence changed concurrently (deleted or newly created while scanning),
     * - target file on disk is corrupted (never blindly overwrites corrupted local files),
     * - current on-disk trip is equal or fresher according to [isIncomingFresher].
     */
    @Throws(TripPersistenceError::class)
    fun saveFromSyncIfUnchanged(
        trip: RecordedTrip,
        expectedSessionRevision: Long,
        expectedExistedAtScan: Boolean,
        isIncomingFresher: (incoming: RecordedTrip, currentLocal: RecordedTrip) -> Boolean
    ): SyncStoreWriteOutcome = synchronized(lock) {
        val currentRev = sessionMutationRevision[trip.id] ?: 0L
        if (currentRev != expectedSessionRevision) {
            return@synchronized SyncStoreWriteOutcome.SKIPPED_CONCURRENT_MUTATION
        }
        when (val diskOutcome = findValidFormalTripLocked(trip.id)) {
            is TripFileReadOutcome.IOFailure -> throw diskOutcome.error
            is TripFileReadOutcome.Corrupted -> return@synchronized SyncStoreWriteOutcome.SKIPPED_LOCAL_CORRUPTED
            is TripFileReadOutcome.NotFound -> {
                if (expectedExistedAtScan) {
                    return@synchronized SyncStoreWriteOutcome.SKIPPED_CONCURRENT_MUTATION
                }
            }
            is TripFileReadOutcome.Valid -> {
                if (!expectedExistedAtScan) {
                    return@synchronized SyncStoreWriteOutcome.SKIPPED_CONCURRENT_MUTATION
                }
                if (!isIncomingFresher(trip, diskOutcome.value)) {
                    return@synchronized SyncStoreWriteOutcome.SKIPPED_LOCAL_NEWER
                }
            }
        }
        saveLocked(trip)
        SyncStoreWriteOutcome.APPLIED
    }

    /**
     * Atomic CAS deletion for cloud sync. Skips deletion if local session was concurrently mutated.
     */
    @Throws(TripPersistenceError::class)
    fun deleteFromSyncIfUnchanged(
        sessionId: String,
        expectedSessionRevision: Long
    ): SyncStoreWriteOutcome = synchronized(lock) {
        val currentRev = sessionMutationRevision[sessionId] ?: 0L
        if (currentRev != expectedSessionRevision) {
            return@synchronized SyncStoreWriteOutcome.SKIPPED_CONCURRENT_MUTATION
        }
        deleteLocked(sessionId)
        SyncStoreWriteOutcome.APPLIED
    }

    /**
     * Scans all top-level `.json` trip files in [storageDir], strictly separating:
     * - valid decoded trips,
     * - corrupted files (bytes read successfully, JSON decode or field validation failed),
     * - I/O read failures (e.g. `EIO` / `EACCES`, which MUST NOT be quarantined or treated as corrupted).
     * Does NOT mutate or delete any files.
     */
    fun scanFormalTripFiles(): FormalTripScanResult = synchronized(lock) {
        scanFormalTripFilesLocked()
    }

    private fun scanFormalTripFilesLocked(): FormalTripScanResult {
        val files = try {
            fileSystem.contentsOfDirectory(storageDir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                return FormalTripScanResult(emptyMap(), emptyList(), emptyList())
            }
            val classified = TripPersistenceError.classify(t)
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.warn(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.TRIP_IO,
                event = "formal_scan_dir_failed",
                message = "扫描正式行程目录失败",
                kv = mapOf("error" to classified.userFacingMessage)
            )
            return FormalTripScanResult(
                validBySessionId = emptyMap(),
                corruptedFiles = emptyList(),
                ioFailures = listOf(
                    FormalTripScanResult.IOFailureEntry(
                        file = storageDir,
                        error = TripPersistenceError.classify(t)
                    )
                )
            )
        }

        val validMap = LinkedHashMap<String, FormalTripScanResult.ValidEntry>()
        val corrupted = mutableListOf<FormalTripScanResult.CorruptedEntry>()
        val ioFailures = mutableListOf<FormalTripScanResult.IOFailureEntry>()

        for (file in files) {
            if (!file.extension.equals("json", ignoreCase = true)) continue
            val data = try {
                fileSystem.readData(file)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) continue
                ioFailures.add(
                    FormalTripScanResult.IOFailureEntry(
                        file = file,
                        sessionIdPrefixHint = extractSessionIdPrefixHint(file),
                        error = TripPersistenceError.classify(t)
                    )
                )
                continue
            }
            val trip = decodeValidTrip(data)
            if (trip != null) {
                val existing = validMap[trip.id]
                val newIsCanonical = isCanonicalV2FileName(file.name, trip.id)
                val existingIsCanonical = existing != null && isCanonicalV2FileName(existing.file.name, trip.id)
                val shouldReplace = when {
                    existing == null -> true
                    newIsCanonical && !existingIsCanonical -> true
                    !newIsCanonical && existingIsCanonical -> false
                    else -> trip.trackPoints.size > existing.trip.trackPoints.size ||
                        (trip.trackPoints.size == existing.trip.trackPoints.size &&
                            trip.summary.endedAt > existing.trip.summary.endedAt)
                }
                if (shouldReplace) {
                    validMap[trip.id] = FormalTripScanResult.ValidEntry(trip = trip, file = file)
                }
            } else {
                corrupted.add(
                    FormalTripScanResult.CorruptedEntry(
                        file = file,
                        sessionIdPrefixHint = extractSessionIdPrefixHint(file),
                        reason = "JSON 解码失败或核心字段校验不通过"
                    )
                )
            }
        }
        return FormalTripScanResult(
            validBySessionId = validMap,
            corruptedFiles = corrupted,
            ioFailures = ioFailures
        )
    }

    /**
     * Disk-backed full `sessionId` lookup for idempotent archiving & high-priority arbitration.
     * - Filters standard `trip_<ts>_<prefix8>.json` files by filename first so unrelated historical trips
     *   are NEVER opened or decoded (and their I/O errors never block new trips).
     * - Still checks non-standard legacy `.json` filenames via lightweight summary-header decode for compatibility.
     * - Only performs full [RecordedTrip] decoding when `summary.id == sessionId` matches.
     */
    fun findValidFormalTrip(sessionId: String): TripFileReadOutcome<RecordedTrip> = synchronized(lock) {
        findValidFormalTripLocked(sessionId)
    }

    private fun findValidFormalTripLocked(sessionId: String): TripFileReadOutcome<RecordedTrip> {
        val files = try {
            fileSystem.contentsOfDirectory(storageDir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                return TripFileReadOutcome.NotFound
            }
            return TripFileReadOutcome.IOFailure(TripPersistenceError.classify(t))
        }

        val targetPrefix = sessionId.take(8)
        val directCandidates = mutableListOf<File>()
        val legacyNonStandardCandidates = mutableListOf<File>()

        for (file in files) {
            if (!file.extension.equals("json", ignoreCase = true)) continue
            val prefixHint = extractStandardSessionIdPrefix(file)
            if (prefixHint != null) {
                if (prefixHint == targetPrefix || file.name.contains(sessionId)) {
                    directCandidates.add(file)
                }
            } else {
                legacyNonStandardCandidates.add(file)
            }
        }

        var bestMatch: RecordedTrip? = null
        var bestMatchIsCanonical = false
        var candidateIOFailure: TripPersistenceError? = null
        var directCorruptedReason: String? = null

        val orderedCandidates = directCandidates.map { it to true } +
            legacyNonStandardCandidates.map { it to false }

        for ((file, isDirectCandidate) in orderedCandidates) {
            val data = try {
                fileSystem.readData(file)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) continue
                if (candidateIOFailure == null) {
                    candidateIOFailure = TripPersistenceError.classify(t)
                }
                continue
            }

            val headerSummary = decodeSummaryHeader(data)
            if (headerSummary != null) {
                if (headerSummary.id != sessionId) {
                    continue
                }
                val fullTrip = decodeValidTrip(data, expectedSessionId = sessionId)
                if (fullTrip != null) {
                    val existing = bestMatch
                    val newIsCanonical = isCanonicalV2FileName(file.name, sessionId)
                    val shouldReplace = when {
                        existing == null -> true
                        newIsCanonical && !bestMatchIsCanonical -> true
                        !newIsCanonical && bestMatchIsCanonical -> false
                        else -> fullTrip.trackPoints.size > existing.trackPoints.size ||
                            (fullTrip.trackPoints.size == existing.trackPoints.size &&
                                fullTrip.summary.endedAt > existing.summary.endedAt)
                    }
                    if (shouldReplace) {
                        bestMatch = fullTrip
                        bestMatchIsCanonical = newIsCanonical
                    }
                } else if (isDirectCandidate && directCorruptedReason == null) {
                    directCorruptedReason = "正式行程文件（${file.name}）完整校验失败"
                }
            } else if (isDirectCandidate && directCorruptedReason == null) {
                directCorruptedReason = "正式行程文件（${file.name}）JSON 解码失败"
            }
        }

        bestMatch?.let { return TripFileReadOutcome.Valid(it) }
        candidateIOFailure?.let { return TripFileReadOutcome.IOFailure(it) }
        directCorruptedReason?.let { return TripFileReadOutcome.Corrupted(it) }
        return TripFileReadOutcome.NotFound
    }

    /**
     * Moves a corrupted file (or directory) into `CustomTrips/Quarantine/` with a timestamped suffix,
     * preserving the original filename and never silently destroying evidence.
     */
    fun quarantineItem(file: File, nowSec: Double = System.currentTimeMillis() / 1000.0): File? = synchronized(lock) {
        if (fileSystem.probeFileExistence(file) != FileExistenceOutcome.Exists) return@synchronized null
        try {
            fileSystem.createDirectory(quarantineDir, fileProtection = true)
            val stamp = nowSec.roundToLong()
            val suffix = UUID.randomUUID().toString().take(6)
            val dst = File(quarantineDir, "${file.name}.quarantine_${stamp}_$suffix")
            fileSystem.moveItem(file, dst)
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.warn(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.TRIP_IO,
                event = "corrupted_trip_quarantined",
                message = "已隔离损坏的行程文件",
                kv = mapOf("src" to file.name, "dst" to dst.name)
            )
            dst
        } catch (t: Throwable) {
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.error(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.TRIP_IO,
                event = "quarantine_move_failed",
                message = "隔离损坏行程文件失败",
                kv = mapOf("src" to file.name, "error" to (t.message ?: t.javaClass.simpleName))
            )
            null
        }
    }

    /**
     * Loads all valid recorded trips sorted newest-first.
     * Gracefully upgrades legacy Stage-1 summary-only JSON files (`trackPoints = emptyList()`)
     * and skips corrupted files without rewriting legacy files.
     */
    fun loadAll(): List<RecordedTrip> {
        val scan = scanFormalTripFiles()
        return scan.validBySessionId.values
            .map { it.trip }
            .sortedByDescending { it.summary.startedAt }
    }

    @Throws(TripPersistenceError::class)
    private fun deleteLocked(tripId: String) {
        val files = try {
            fileSystem.contentsOfDirectory(storageDir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                bumpRevisionLocked(tripId)
                return
            }
            throw TripPersistenceError.classify(t)
        }

        val targetPrefix = tripId.take(8)
        val directCandidates = mutableListOf<File>()
        val legacyNonStandardCandidates = mutableListOf<File>()

        for (file in files) {
            if (!file.extension.equals("json", ignoreCase = true)) continue
            val prefixHint = extractStandardSessionIdPrefix(file)
            if (prefixHint != null) {
                if (prefixHint == targetPrefix || file.name.contains(tripId)) {
                    directCandidates.add(file)
                }
            } else {
                legacyNonStandardCandidates.add(file)
            }
        }

        val orderedCandidates = directCandidates + legacyNonStandardCandidates
        val legacyMatches = mutableListOf<File>()
        val canonicalMatches = mutableListOf<File>()
        var candidateIOFailure: TripPersistenceError? = null

        // Pass 1: Read & classify all candidates FIRST (fail-closed if any candidate read fails to prevent resurrection).
        for (file in orderedCandidates) {
            val data = try {
                fileSystem.readData(file)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) continue
                if (candidateIOFailure == null) {
                    candidateIOFailure = TripPersistenceError.classify(t)
                }
                continue
            }

            val matchesTarget = decodeSummaryHeader(data)?.let { it.id == tripId }
                ?: decodeValidTrip(data)?.let { it.id == tripId }
                ?: false

            if (matchesTarget) {
                if (isCanonicalV2FileName(file.name, tripId)) {
                    canonicalMatches.add(file)
                } else {
                    legacyMatches.add(file)
                }
            }
        }

        if (candidateIOFailure != null) {
            throw candidateIOFailure
        }

        // Pass 2 (F07 R1): Delete legacy files FIRST, then canonical v2 file LAST.
        for (file in legacyMatches + canonicalMatches) {
            try {
                fileSystem.removeItem(file)
                pendingLegacyCleanupByTripId[tripId]?.remove(file.absolutePath)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    throw TripPersistenceError.classify(t)
                }
            }
        }
        pendingLegacyCleanupByTripId.remove(tripId)
        bumpRevisionLocked(tripId)
    }

    /**
     * Deletes the trip matching [tripId] from disk. Throws [TripPersistenceError] on failure.
     * Reuses prefix-filtered lookup and strict I/O error classification so unreadable target files
     * (`EIO` / `EACCES`) NEVER silently succeed.
     */
    @Throws(TripPersistenceError::class)
    fun delete(tripId: String, notifySyncHooks: Boolean = true) {
        synchronized(lock) {
            deleteLocked(tripId)
        }
        if (notifySyncHooks) {
            onTripDeleted?.invoke(tripId)
        }
    }

    /** Updates a stored trip's user note and `updatedAt` timestamp atomically inside a single [lock]. */
    @Throws(TripPersistenceError::class)
    fun updateNote(
        tripId: String,
        note: String?,
        updatedAt: Double = System.currentTimeMillis() / 1000.0,
        notifySyncHooks: Boolean = true
    ): RecordedTrip? {
        val updated = synchronized(lock) {
            when (val outcome = findValidFormalTripLocked(tripId)) {
                is TripFileReadOutcome.Valid -> {
                    val next = outcome.value.updatingNote(note, at = updatedAt)
                    saveLocked(next)
                    next
                }
                is TripFileReadOutcome.NotFound -> null
                is TripFileReadOutcome.Corrupted -> throw TripPersistenceError.CorruptedFile(tripId, outcome.reason)
                is TripFileReadOutcome.IOFailure -> throw outcome.error
            }
        }
        if (updated != null && notifySyncHooks) {
            onTripSaved?.invoke(updated)
        }
        return updated
    }

    /** Deletes all stored trips. Throws [TripPersistenceError] on failure. */
    @Throws(TripPersistenceError::class)
    fun deleteAll() {
        synchronized(lock) {
            val files = try {
                fileSystem.contentsOfDirectory(storageDir)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) return@synchronized
                throw TripPersistenceError.classify(t)
            }
            try {
                for (file in files) {
                    if (file.extension.equals("json", ignoreCase = true)) {
                        fileSystem.removeItem(file)
                    }
                }
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    throw TripPersistenceError.classify(t)
                }
            }
            mutationRevision += 1L
            for (key in sessionMutationRevision.keys.toList()) {
                sessionMutationRevision[key] = mutationRevision
            }
        }
    }

    /** Writes a GPX 1.1 file to [exportDir] and returns the file for FileProvider sharing. */
    @Throws(TripPersistenceError::class)
    fun exportGPXFile(trip: RecordedTrip, exportDir: File): File {
        return try {
            fileSystem.createDirectory(exportDir, fileProtection = false)
            val target = File(exportDir, TripExportFormatter.suggestedFileName(trip, "gpx"))
            val content = TripExportFormatter.makeGPX(trip)
            fileSystem.writeAtomic(content.toByteArray(Charsets.UTF_8), target, fileProtection = false)
            target
        } catch (t: Throwable) {
            throw TripPersistenceError.classify(t)
        }
    }

    /** Writes a CSV file to [exportDir] and returns the file for FileProvider sharing. */
    @Throws(TripPersistenceError::class)
    fun exportCSVFile(trip: RecordedTrip, exportDir: File): File {
        return try {
            fileSystem.createDirectory(exportDir, fileProtection = false)
            val target = File(exportDir, TripExportFormatter.suggestedFileName(trip, "csv"))
            val content = TripExportFormatter.makeCSV(trip)
            fileSystem.writeAtomic(content.toByteArray(Charsets.UTF_8), target, fileProtection = false)
            target
        } catch (t: Throwable) {
            throw TripPersistenceError.classify(t)
        }
    }

    /** F06: Fail-closed privacy-masked GPX 1.1 file export. */
    fun exportMaskedGPXFile(
        trip: RecordedTrip,
        policy: com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy,
        exportDir: File,
        title: String? = null
    ): Result<File> {
        val content = TripExportFormatter.exportMaskedGPXResult(trip, policy, title)
            .getOrElse { return Result.failure(it) }
        return runCatching {
            fileSystem.createDirectory(exportDir, fileProtection = false)
            val target = File(exportDir, TripExportFormatter.suggestedFileName(trip, "gpx"))
            fileSystem.writeAtomic(content.toByteArray(Charsets.UTF_8), target, fileProtection = false)
            target
        }.recoverCatching { throw TripPersistenceError.classify(it) }
    }

    /** F06: Fail-closed privacy-masked CSV file export. */
    fun exportMaskedCSVFile(
        trip: RecordedTrip,
        policy: com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy,
        exportDir: File,
        includeExtendedV2Columns: Boolean = false
    ): Result<File> {
        val content = TripExportFormatter.exportMaskedCSVResult(trip, policy, includeExtendedV2Columns)
            .getOrElse { return Result.failure(it) }
        return runCatching {
            fileSystem.createDirectory(exportDir, fileProtection = false)
            val target = File(exportDir, TripExportFormatter.suggestedFileName(trip, "csv"))
            fileSystem.writeAtomic(content.toByteArray(Charsets.UTF_8), target, fileProtection = false)
            target
        }.recoverCatching { throw TripPersistenceError.classify(it) }
    }

    fun fileForTrip(summary: CustomTripArchiveSummary): File = synchronized(lock) {
        canonicalV2FileLocked(summary.id)
    }

    private fun canonicalV2FileLocked(sessionId: String): File {
        return File(storageDir, canonicalV2FileName(sessionId))
    }

    companion object {
        const val DEFAULT_MINIMUM_DISTANCE_KM: Double = 0.10

        /** F07 R1: Canonical v2 filename `trip_id_<safePrefix8>_<sha256Hex16>.json` (independent of startedAt). */
        fun canonicalV2FileName(sessionId: String): String {
            val safePrefix = sessionId.take(8).map { ch ->
                if (ch.isLetterOrDigit() || ch == '-') ch else '_'
            }.joinToString("").ifEmpty { "id" }
            val hash16 = sha256Hex(sessionId.toByteArray(Charsets.UTF_8)).take(16)
            return "trip_id_${safePrefix}_$hash16.json"
        }

        fun isCanonicalV2FileName(fileName: String, sessionId: String): Boolean {
            return fileName == canonicalV2FileName(sessionId)
        }

        fun sha256Hex(data: ByteArray): String {
            val md = java.security.MessageDigest.getInstance("SHA-256")
            return md.digest(data).joinToString("") { "%02x".format(it) }
        }

        /**
         * F07 R2/R3: Full local persistence digest covering EVERY persisted field of [RecordedTrip].
         * Strictly distinct from `NDTRIP-CANON-V2` cloud hash (which intentionally omits local-only fields).
         */
        fun localPersistenceDigestHexThrowing(trip: RecordedTrip): String {
            val encoded = TripJsonCodec.encodeRecordedTrip(trip)
            return sha256Hex(encoded.toByteArray(Charsets.UTF_8))
        }

        fun localPersistenceDigestHex(trip: RecordedTrip): String {
            return localPersistenceDigestHexThrowing(trip)
        }

        /** Strict validation of a trip summary's identity, timestamps, and numeric integrity. */
        fun isValidSummary(summary: CustomTripArchiveSummary): Boolean {
            if (summary.id.trim().isEmpty()) return false
            if (!summary.startedAt.isFinite() || summary.startedAt <= 0.0) return false
            if (!summary.endedAt.isFinite() || summary.endedAt < summary.startedAt) return false
            if (!summary.distanceKm.isFinite() || summary.distanceKm < 0.0) return false
            if (!summary.durationSec.isFinite() || summary.durationSec < 0.0) return false
            if (!summary.maxSpeedKmh.isFinite() || summary.maxSpeedKmh < 0.0) return false
            if (!summary.avgSpeedKmh.isFinite() || summary.avgSpeedKmh < 0.0) return false
            if (!summary.peakPowerWatts.isFinite() || summary.peakPowerWatts < 0.0) return false
            if (!summary.peakRegenWatts.isFinite() || summary.peakRegenWatts < 0.0) return false
            if (!summary.consumedWh.isFinite() || summary.consumedWh < 0.0) return false
            if (!summary.regenWh.isFinite() || summary.regenWh < 0.0) return false
            summary.avgWhPerKm?.let { if (!it.isFinite() || it < 0.0) return false }
            summary.maxCellTempC?.let { if (!it.isFinite()) return false }
            summary.maxMosTempC?.let { if (!it.isFinite()) return false }
            return true
        }

        /** Strict validation of a decoded [RecordedTrip] (optionally enforcing `summary.id == expectedSessionId`). */
        fun isValidRecordedTrip(trip: RecordedTrip, expectedSessionId: String? = null): Boolean {
            if (trip.schemaVersion < 1) return false
            if (!isValidSummary(trip.summary)) return false
            if (expectedSessionId != null && trip.summary.id != expectedSessionId) return false
            for (pt in trip.trackPoints) {
                if (!pt.timestamp.isFinite() ||
                    !pt.latitude.isFinite() ||
                    !pt.longitude.isFinite() ||
                    !pt.altitudeMeters.isFinite() ||
                    !pt.speedKmh.isFinite()
                ) {
                    return false
                }
                pt.powerWatts?.let { if (!it.isFinite()) return false }
            }
            trip.segments?.let { segs ->
                val totalPoints = trip.trackPoints.size.toLong()
                for (seg in segs) {
                    if (seg.id.trim().isEmpty()) return false
                    if (!seg.startedAt.isFinite() || !seg.endedAt.isFinite() || seg.endedAt < seg.startedAt) return false
                    if (!seg.distanceKm.isFinite() || seg.distanceKm < 0.0) return false
                    if (!seg.movingDurationSec.isFinite() || seg.movingDurationSec < 0.0) return false
                    if (seg.pointStartIndex < 0 || seg.pointCount <= 0) return false
                    val endLong = seg.pointStartIndex.toLong() + seg.pointCount.toLong()
                    if (endLong > totalPoints) return false
                }
            }
            return true
        }

        /** Decodes either a Stage 2 [RecordedTrip] JSON or a legacy Stage 1 summary-only JSON without mutating files. */
        fun decodeValidTrip(data: ByteArray, expectedSessionId: String? = null): RecordedTrip? {
            val raw = runCatching { String(data, Charsets.UTF_8) }.getOrNull() ?: return null
            val decoded = TripJsonCodec.decodeRecordedTripOrLegacy(raw) ?: return null
            return if (isValidRecordedTrip(decoded, expectedSessionId = expectedSessionId)) decoded else null
        }

        private fun decodeSummaryHeader(data: ByteArray): CustomTripArchiveSummary? {
            val raw = runCatching { String(data, Charsets.UTF_8) }.getOrNull() ?: return null
            return TripJsonCodec.decodeSummaryHeaderOnly(raw)
        }

        internal fun extractSessionIdPrefixHint(file: File): String? = extractStandardSessionIdPrefix(file)

        /**
         * Returns the `<prefix>` component when the filename matches EITHER canonical v2
         * `trip_id_<prefix>_<hash16>.json` OR legacy `trip_<digits>_<prefix>.json`.
         * Returns `null` for non-standard `.json` files.
         */
        internal fun extractStandardSessionIdPrefix(file: File): String? {
            val base = file.nameWithoutExtension
            if (base.startsWith("trip_id_")) {
                val rest = base.removePrefix("trip_id_")
                val lastUnderscore = rest.lastIndexOf('_')
                if (lastUnderscore > 0 && rest.length - lastUnderscore - 1 == 16) {
                    val prefix = rest.substring(0, lastUnderscore)
                    if (prefix.isNotEmpty()) return prefix
                }
                return null
            }
            val parts = base.split('_')
            if (parts.size != 3 ||
                parts[0] != "trip" ||
                parts[1].isEmpty() ||
                !parts[1].all { it.isDigit() } ||
                parts[2].isEmpty()
            ) {
                return null
            }
            return parts[2]
        }
    }
}

/**
 * Lightweight, zero-dependency JSON codec for [RecordedTrip], legacy [CustomTripArchiveSummary],
 * [SequencedTripTrackPoint], [TripDraftMeta], [FrozenTripArchivePacket], and [PendingRetryTripRecord].
 * Avoids Android `org.json` runtime stubs in JVM unit tests.
 */
internal object TripJsonCodec {

    fun encodeRecordedTrip(trip: RecordedTrip): String {
        val sb = StringBuilder(trip.trackPoints.size * 128 + 512)
        appendRecordedTrip(sb, trip, indent = "")
        sb.append('\n')
        return sb.toString()
    }

    fun encodeSequencedTrackPoint(item: SequencedTripTrackPoint): String {
        val sb = StringBuilder(160)
        appendSequencedTrackPoint(sb, item)
        return sb.toString()
    }

    fun encodeTripDraftMeta(meta: TripDraftMeta): String {
        val sb = StringBuilder(512)
        sb.append("{\n")
        sb.append("  \"accumulatedActiveDurationSec\": ").append(fmtNum(meta.accumulatedActiveDurationSec, 4)).append(",\n")
        sb.append("  \"checkpointSequence\": ").append(meta.checkpointSequence).append(",\n")
        sb.append("  \"consumedWh\": ").append(fmtNum(meta.consumedWh, 4)).append(",\n")
        sb.append("  \"deviceId\": ").append(optStr(meta.deviceId)).append(",\n")
        sb.append("  \"distanceKm\": ").append(fmtNum(meta.distanceKm, 4)).append(",\n")
        sb.append("  \"lastActiveWallTimestamp\": ").append(fmtNum(meta.lastActiveWallTimestamp, 4)).append(",\n")
        sb.append("  \"maxCellDeltaMv\": ").append(meta.maxCellDeltaMv?.toString() ?: "null").append(",\n")
        sb.append("  \"maxCellTempC\": ").append(optNum(meta.maxCellTempC, 4)).append(",\n")
        sb.append("  \"maxMosTempC\": ").append(optNum(meta.maxMosTempC, 4)).append(",\n")
        sb.append("  \"maxSpeedKmh\": ").append(fmtNum(meta.maxSpeedKmh, 4)).append(",\n")
        sb.append("  \"peakChargeCurrentA\": ").append(fmtNum(meta.peakChargeCurrentA, 4)).append(",\n")
        sb.append("  \"peakDischargeCurrentA\": ").append(fmtNum(meta.peakDischargeCurrentA, 4)).append(",\n")
        sb.append("  \"peakPowerWatts\": ").append(fmtNum(meta.peakPowerWatts, 4)).append(",\n")
        sb.append("  \"peakRegenWatts\": ").append(fmtNum(meta.peakRegenWatts, 4)).append(",\n")
        sb.append("  \"regenWh\": ").append(fmtNum(meta.regenWh, 4)).append(",\n")
        sb.append("  \"schemaVersion\": ").append(meta.schemaVersion).append(",\n")
        sb.append("  \"sessionId\": ").append(escStr(meta.sessionId)).append(",\n")
        sb.append("  \"startedAt\": ").append(fmtNum(meta.startedAt, 4)).append(",\n")
        if (meta.vehicleKey != null) {
            sb.append("  \"vehicleKey\": ").append(optStr(meta.vehicleKey)).append(",\n")
        }
        sb.append("  \"vehicleOdometerCheckDeltaKm\": ").append(fmtNum(meta.vehicleOdometerCheckDeltaKm, 4)).append("\n")
        sb.append("}\n")
        return sb.toString()
    }

    fun encodePendingRetryRecord(record: PendingRetryTripRecord): String {
        val sb = StringBuilder(record.trip.trackPoints.size * 128 + 1024)
        sb.append("{\n")
        sb.append("  \"createdAt\": ").append(fmtNum(record.createdAt, 4)).append(",\n")
        sb.append("  \"frozenPacket\": ")
        if (record.frozenPacket != null) {
            appendFrozenPacket(sb, record.frozenPacket, indent = "  ")
        } else {
            sb.append("null")
        }
        sb.append(",\n")
        sb.append("  \"lastAttemptAt\": ").append(fmtNum(record.lastAttemptAt, 4)).append(",\n")
        sb.append("  \"lastErrorMessage\": ").append(escStr(record.lastErrorMessage)).append(",\n")
        sb.append("  \"retryCount\": ").append(record.retryCount).append(",\n")
        sb.append("  \"trip\": ")
        appendRecordedTrip(sb, record.trip, indent = "  ")
        sb.append("\n}\n")
        return sb.toString()
    }

    private fun appendRecordedTrip(sb: StringBuilder, trip: RecordedTrip, indent: String) {
        val inner = "$indent  "
        sb.append("{\n")
        sb.append(inner).append("\"schemaVersion\": ").append(trip.schemaVersion).append(",\n")
        sb.append(inner).append("\"summary\": ")
        appendSummary(sb, trip.summary, indent = inner)
        sb.append(",\n")
        sb.append(inner).append("\"trackPoints\": [")
        if (trip.trackPoints.isNotEmpty()) {
            sb.append('\n')
            val ptIndent = "$inner  "
            trip.trackPoints.forEachIndexed { idx, pt ->
                sb.append(ptIndent)
                appendTrackPoint(sb, pt)
                if (idx < trip.trackPoints.lastIndex) sb.append(',')
                sb.append('\n')
            }
            sb.append(inner)
        }
        val segs = trip.segments
        val lin = trip.editLineage
        sb.append("]")
        if (segs != null) {
            sb.append(",\n").append(inner).append("\"segments\": [")
            segs.forEachIndexed { idx, seg ->
                if (idx > 0) sb.append(',')
                sb.append('{')
                sb.append("\"id\":").append(escStr(seg.id)).append(',')
                seg.sourceTripId?.let { sb.append("\"sourceTripId\":").append(escStr(it)).append(',') }
                sb.append("\"startedAt\":").append(fmtNum(seg.startedAt, 4)).append(',')
                sb.append("\"endedAt\":").append(fmtNum(seg.endedAt, 4)).append(',')
                sb.append("\"pointStartIndex\":").append(seg.pointStartIndex).append(',')
                sb.append("\"pointCount\":").append(seg.pointCount).append(',')
                sb.append("\"distanceKm\":").append(fmtNum(seg.distanceKm, 4)).append(',')
                sb.append("\"movingDurationSec\":").append(fmtNum(seg.movingDurationSec, 4))
                seg.stopGapBeforeSec?.takeIf { it.isFinite() }?.let {
                    sb.append(",\"stopGapBeforeSec\":").append(fmtNum(it, 4))
                }
                sb.append('}')
            }
            sb.append(']')
        }
        if (lin != null) {
            sb.append(",\n").append(inner).append("\"editLineage\": {")
            sb.append("\"editId\":").append(escStr(lin.editId)).append(',')
            sb.append("\"kind\":").append(escStr(lin.kind)).append(',')
            sb.append("\"editedAt\":").append(fmtNum(lin.editedAt, 4)).append(',')
            sb.append("\"sourceTripIds\":[").append(lin.sourceTripIds.joinToString(",") { escStr(it) }).append("],")
            sb.append("\"siblingResultIds\":[").append(lin.siblingResultIds.joinToString(",") { escStr(it) }).append("]")
            lin.splitTimestamp?.takeIf { it.isFinite() }?.let {
                sb.append(",\"splitTimestamp\":").append(fmtNum(it, 4))
            }
            lin.partIndex?.let { sb.append(",\"partIndex\":").append(it) }
            lin.restoredFromTripId?.let { sb.append(",\"restoredFromTripId\":").append(escStr(it)) }
            sb.append('}')
        }
        sb.append("\n")
        sb.append(indent).append('}')
    }

    private fun appendFrozenPacket(sb: StringBuilder, packet: FrozenTripArchivePacket, indent: String) {
        val inner = "$indent  "
        sb.append("{\n")
        sb.append(inner).append("\"frozenAt\": ").append(fmtNum(packet.frozenAt, 4)).append(",\n")
        sb.append(inner).append("\"lastFlushedSequence\": ").append(packet.lastFlushedSequence).append(",\n")
        sb.append(inner).append("\"reason\": ").append(escStr(packet.reason)).append(",\n")
        sb.append(inner).append("\"sessionId\": ").append(escStr(packet.sessionId)).append(",\n")
        sb.append(inner).append("\"summary\": ")
        appendSummary(sb, packet.summary, indent = inner)
        sb.append(",\n")
        sb.append(inner).append("\"tailTrackPoints\": [")
        if (packet.tailTrackPoints.isNotEmpty()) {
            sb.append('\n')
            val itemIndent = "$inner  "
            packet.tailTrackPoints.forEachIndexed { idx, item ->
                sb.append(itemIndent)
                appendSequencedTrackPoint(sb, item)
                if (idx < packet.tailTrackPoints.lastIndex) sb.append(',')
                sb.append('\n')
            }
            sb.append(inner)
        }
        sb.append("],\n")
        sb.append(inner).append("\"totalTrackPointCount\": ").append(packet.totalTrackPointCount).append("\n")
        sb.append(indent).append('}')
    }

    private fun appendSequencedTrackPoint(sb: StringBuilder, item: SequencedTripTrackPoint) {
        sb.append("{\"point\":")
        appendTrackPoint(sb, item.point)
        sb.append(",\"seq\":").append(item.seq).append('}')
    }

    internal fun encodeTripBackupBundle(bundle: TripBackupBundle): String {
        val sb = StringBuilder(bundle.trips.size * 512 + 256)
        sb.append("{\n")
        sb.append("  \"bundleVersion\": ").append(bundle.bundleVersion).append(",\n")
        sb.append("  \"deletedSessionIds\": [")
        bundle.deletedSessionIds.forEachIndexed { idx, sid ->
            if (idx > 0) sb.append(", ")
            sb.append(escStr(sid))
        }
        sb.append("],\n")
        sb.append("  \"exportedAt\": ").append(fmtNum(bundle.exportedAt, 4)).append(",\n")
        sb.append("  \"sourcePlatform\": ").append(escStr(bundle.sourcePlatform)).append(",\n")
        sb.append("  \"trips\": [")
        if (bundle.trips.isNotEmpty()) {
            sb.append('\n')
            bundle.trips.forEachIndexed { idx, trip ->
                sb.append("    ")
                appendRecordedTrip(sb, trip, indent = "    ")
                if (idx < bundle.trips.lastIndex) sb.append(',')
                sb.append('\n')
            }
            sb.append("  ")
        }
        sb.append("]\n")
        sb.append("}\n")
        return sb.toString()
    }

    @Suppress("UNCHECKED_CAST")
    internal fun decodeTripBackupBundle(raw: String): TripBackupBundle? {
        val root = parseJsonObject(raw) ?: return null
        val bundleVersion = (root["bundleVersion"] as? Number)?.toInt() ?: return null
        if (bundleVersion < 1) return null
        val rawTrips = root["trips"] as? List<Any?> ?: return null
        val trips = ArrayList<RecordedTrip>(rawTrips.size)
        for (item in rawTrips) {
            val tripMap = item as? Map<String, Any?> ?: continue
            val trip = mapToRecordedTrip(tripMap) ?: continue
            trips.add(trip)
        }
        val deletedIds = (root["deletedSessionIds"] as? List<Any?>)
            ?.mapNotNull { it as? String }
            ?: emptyList()
        val exportedAt = (root["exportedAt"] as? Number)?.toDouble() ?: (System.currentTimeMillis() / 1000.0)
        val sourcePlatform = (root["sourcePlatform"] as? String) ?: "unknown"
        return TripBackupBundle(
            bundleVersion = bundleVersion,
            exportedAt = exportedAt,
            sourcePlatform = sourcePlatform,
            trips = trips,
            deletedSessionIds = deletedIds
        )
    }

    private fun appendTrackPoint(sb: StringBuilder, pt: TripTrackPoint) {
        sb.append('{')
        sb.append("\"altitudeMeters\":").append(fmtNum(pt.altitudeMeters, 2)).append(',')
        sb.append("\"cellDeltaMv\":").append(pt.cellDeltaMv?.toString() ?: "null").append(',')
        pt.cellDeltaSampleTimestamp?.takeIf { it.isFinite() }?.let {
            sb.append("\"cellDeltaSampleTimestamp\":").append(it).append(',')
        }
        sb.append("\"currentA\":").append(optNum(pt.currentA, 2)).append(',')
        sb.append("\"gearRaw\":").append(pt.gearRaw?.toString() ?: "null").append(',')
        pt.horizontalAccuracyMeters?.takeIf { it.isFinite() && it >= 0.0 }?.let {
            sb.append("\"horizontalAccuracyMeters\":").append(fmtNum(it, 2)).append(',')
        }
        sb.append("\"latitude\":").append(fmtNum(pt.latitude, 6)).append(',')
        sb.append("\"longitude\":").append(fmtNum(pt.longitude, 6)).append(',')
        sb.append("\"powerWatts\":").append(optNum(pt.powerWatts, 1)).append(',')
        sb.append("\"socPercent\":").append(pt.socPercent?.toString() ?: "null").append(',')
        sb.append("\"speedKmh\":").append(fmtNum(pt.speedKmh, 2)).append(',')
        sb.append("\"timestamp\":").append(fmtNum(pt.timestamp, 3)).append(',')
        sb.append("\"voltageV\":").append(optNum(pt.voltageV, 2))
        sb.append('}')
    }

    private fun appendSummary(sb: StringBuilder, s: CustomTripArchiveSummary, indent: String) {
        val inner = "$indent  "
        sb.append("{\n")
        sb.append(inner).append("\"ambientTempC\": ").append(optNum(s.ambientTempC, 2)).append(",\n")
        sb.append(inner).append("\"archiveReason\": ").append(escStr(s.archiveReason)).append(",\n")
        sb.append(inner).append("\"avgSpeedKmh\": ").append(fmtNum(s.avgSpeedKmh, 4)).append(",\n")
        sb.append(inner).append("\"avgWhPerKm\": ").append(optNum(s.avgWhPerKm, 4)).append(",\n")
        sb.append(inner).append("\"bmsConsumedAhDelta\": ").append(optNum(s.bmsConsumedAhDelta, 4)).append(",\n")
        sb.append(inner).append("\"consumedWh\": ").append(fmtNum(s.consumedWh, 4)).append(",\n")
        sb.append(inner).append("\"distanceKm\": ").append(fmtNum(s.distanceKm, 4)).append(",\n")
        sb.append(inner).append("\"durationSec\": ").append(fmtNum(s.durationSec, 4)).append(",\n")
        sb.append(inner).append("\"elevationGainMeters\": ").append(optNum(s.elevationGainMeters, 2)).append(",\n")
        sb.append(inner).append("\"elevationLossMeters\": ").append(optNum(s.elevationLossMeters, 2)).append(",\n")
        sb.append(inner).append("\"endSocPercent\": ").append(s.endSocPercent?.toString() ?: "null").append(",\n")
        sb.append(inner).append("\"endVoltageV\": ").append(optNum(s.endVoltageV, 3)).append(",\n")
        sb.append(inner).append("\"endedAt\": ").append(fmtNum(s.endedAt, 4)).append(",\n")
        sb.append(inner).append("\"id\": ").append(escStr(s.id)).append(",\n")
        sb.append(inner).append("\"maxCellDeltaMv\": ").append(s.maxCellDeltaMv?.toString() ?: "null").append(",\n")
        sb.append(inner).append("\"maxCellTempC\": ").append(optNum(s.maxCellTempC, 4)).append(",\n")
        sb.append(inner).append("\"maxMosTempC\": ").append(optNum(s.maxMosTempC, 4)).append(",\n")
        sb.append(inner).append("\"maxSpeedKmh\": ").append(fmtNum(s.maxSpeedKmh, 4)).append(",\n")
        sb.append(inner).append("\"minFrontTireBar\": ").append(optNum(s.minFrontTireBar, 3)).append(",\n")
        sb.append(inner).append("\"minRearTireBar\": ").append(optNum(s.minRearTireBar, 3)).append(",\n")
        sb.append(inner).append("\"movingAvgSpeedKmh\": ").append(optNum(s.movingAvgSpeedKmh, 4)).append(",\n")
        sb.append(inner).append("\"movingDurationSec\": ").append(optNum(s.movingDurationSec, 4)).append(",\n")
        sb.append(inner).append("\"note\": ").append(optStr(s.note)).append(",\n")
        sb.append(inner).append("\"peakChargeCurrentA\": ").append(optNum(s.peakChargeCurrentA, 3)).append(",\n")
        sb.append(inner).append("\"peakDischargeCurrentA\": ").append(optNum(s.peakDischargeCurrentA, 3)).append(",\n")
        sb.append(inner).append("\"peakPowerWatts\": ").append(fmtNum(s.peakPowerWatts, 4)).append(",\n")
        sb.append(inner).append("\"peakRegenWatts\": ").append(fmtNum(s.peakRegenWatts, 4)).append(",\n")
        sb.append(inner).append("\"regenWh\": ").append(fmtNum(s.regenWh, 4)).append(",\n")
        sb.append(inner).append("\"startSocPercent\": ").append(s.startSocPercent?.toString() ?: "null").append(",\n")
        sb.append(inner).append("\"startVoltageV\": ").append(optNum(s.startVoltageV, 3)).append(",\n")
        sb.append(inner).append("\"startedAt\": ").append(fmtNum(s.startedAt, 4)).append(",\n")
        sb.append(inner).append("\"updatedAt\": ").append(optNum(s.updatedAt, 4)).append(",\n")
        if (s.vehicleKey != null) {
            sb.append(inner).append("\"vehicleKey\": ").append(optStr(s.vehicleKey)).append(",\n")
        }
        sb.append(inner).append("\"weatherText\": ").append(optStr(s.weatherText)).append("\n")
        sb.append(indent).append('}')
    }

    private fun escStr(s: String): String = buildString(s.length + 2) {
        append('"')
        for (ch in s) {
            when (ch) {
                '\\' -> append("\\\\")
                '"' -> append("\\\"")
                '\n' -> append("\\n")
                '\r' -> append("\\r")
                '\t' -> append("\\t")
                else -> append(ch)
            }
        }
        append('"')
    }

    private fun optStr(s: String?): String = if (s != null) escStr(s) else "null"

    private fun fmtNum(v: Double, digits: Int): String =
        if (v.isFinite()) String.format(Locale.US, "%.${digits}f", v) else "0.0"

    private fun optNum(v: Double?, digits: Int): String =
        if (v != null && v.isFinite()) fmtNum(v, digits) else "null"

    @Suppress("UNCHECKED_CAST")
    fun decodeSummaryHeaderOnly(raw: String): CustomTripArchiveSummary? {
        val root = parseJsonObject(raw) ?: return null
        val summaryObj = root["summary"] as? Map<String, Any?>
        if (summaryObj != null) {
            val schema = (root["schemaVersion"] as? Number)?.toInt()
            if (schema != null && schema < 1) return null
            return mapToSummary(summaryObj)
        }
        return mapToSummary(root)
    }

    @Suppress("UNCHECKED_CAST")
    fun decodeRecordedTripOrLegacy(raw: String): RecordedTrip? {
        val root = parseJsonObject(raw) ?: return null
        val summaryObj = root["summary"] as? Map<String, Any?>
        if (summaryObj != null) {
            return mapToRecordedTrip(root)
        }
        // Legacy Stage-1 summary-only JSON fallback
        val legacySummary = mapToSummary(root) ?: return null
        return RecordedTrip(
            schemaVersion = RecordedTrip.CURRENT_SCHEMA_VERSION,
            summary = legacySummary,
            trackPoints = emptyList()
        )
    }

    fun decodeSequencedTrackPoint(raw: String): SequencedTripTrackPoint? {
        val root = parseJsonObject(raw) ?: return null
        return mapToSequencedTrackPoint(root)
    }

    fun decodeTripDraftMeta(raw: String): TripDraftMeta? {
        val m = parseJsonObject(raw) ?: return null
        val schemaVersion = (m["schemaVersion"] as? Number)?.toInt() ?: return null
        val sessionId = m["sessionId"] as? String ?: return null
        val startedAt = (m["startedAt"] as? Number)?.toDouble() ?: return null
        val lastActiveWallTimestamp = (m["lastActiveWallTimestamp"] as? Number)?.toDouble() ?: return null
        val accumulatedActiveDurationSec = (m["accumulatedActiveDurationSec"] as? Number)?.toDouble() ?: return null
        val distanceKm = (m["distanceKm"] as? Number)?.toDouble() ?: return null
        val consumedWh = (m["consumedWh"] as? Number)?.toDouble() ?: return null
        val regenWh = (m["regenWh"] as? Number)?.toDouble() ?: return null
        val maxSpeedKmh = (m["maxSpeedKmh"] as? Number)?.toDouble() ?: return null
        val peakPowerWatts = (m["peakPowerWatts"] as? Number)?.toDouble() ?: return null
        val peakRegenWatts = (m["peakRegenWatts"] as? Number)?.toDouble() ?: return null
        val checkpointSequence = (m["checkpointSequence"] as? Number)?.toInt() ?: return null
        return TripDraftMeta(
            schemaVersion = schemaVersion,
            sessionId = sessionId,
            startedAt = startedAt,
            lastActiveWallTimestamp = lastActiveWallTimestamp,
            accumulatedActiveDurationSec = accumulatedActiveDurationSec,
            distanceKm = distanceKm,
            consumedWh = consumedWh,
            regenWh = regenWh,
            maxSpeedKmh = maxSpeedKmh,
            peakPowerWatts = peakPowerWatts,
            peakRegenWatts = peakRegenWatts,
            peakDischargeCurrentA = (m["peakDischargeCurrentA"] as? Number)?.toDouble() ?: 0.0,
            peakChargeCurrentA = (m["peakChargeCurrentA"] as? Number)?.toDouble() ?: 0.0,
            maxCellDeltaMv = (m["maxCellDeltaMv"] as? Number)?.toInt(),
            maxCellTempC = (m["maxCellTempC"] as? Number)?.toDouble(),
            maxMosTempC = (m["maxMosTempC"] as? Number)?.toDouble(),
            vehicleOdometerCheckDeltaKm = (m["vehicleOdometerCheckDeltaKm"] as? Number)?.toDouble() ?: 0.0,
            deviceId = m["deviceId"] as? String,
            vehicleKey = m["vehicleKey"] as? String,
            checkpointSequence = checkpointSequence
        )
    }

    @Suppress("UNCHECKED_CAST")
    fun decodePendingRetryRecord(raw: String): PendingRetryTripRecord? {
        val m = parseJsonObject(raw) ?: return null
        val tripObj = m["trip"] as? Map<String, Any?> ?: return null
        val trip = mapToRecordedTrip(tripObj) ?: return null
        val retryCount = (m["retryCount"] as? Number)?.toInt() ?: return null
        val lastErrorMessage = m["lastErrorMessage"] as? String ?: return null
        val createdAt = (m["createdAt"] as? Number)?.toDouble() ?: return null
        val lastAttemptAt = (m["lastAttemptAt"] as? Number)?.toDouble() ?: return null
        val frozenRaw = m["frozenPacket"]
        val frozenPacket = if (frozenRaw == null) {
            null
        } else {
            val fpMap = frozenRaw as? Map<String, Any?> ?: return null
            mapToFrozenPacket(fpMap) ?: return null
        }
        return PendingRetryTripRecord(
            trip = trip,
            frozenPacket = frozenPacket,
            retryCount = retryCount,
            lastErrorMessage = lastErrorMessage,
            createdAt = createdAt,
            lastAttemptAt = lastAttemptAt
        )
    }

    @Suppress("UNCHECKED_CAST")
    internal fun parseJsonObject(raw: String): Map<String, Any?>? {
        val parser = MiniJsonParser(raw)
        val parsed = runCatching { parser.parseFullValue() }.getOrNull() ?: return null
        return parsed as? Map<String, Any?>
    }

    @Suppress("UNCHECKED_CAST")
    private fun mapToRecordedTrip(root: Map<String, Any?>): RecordedTrip? {
        val summaryObj = root["summary"] as? Map<String, Any?> ?: return null
        val summary = mapToSummary(summaryObj) ?: return null
        val schema = (root["schemaVersion"] as? Number)?.toInt() ?: RecordedTrip.CURRENT_SCHEMA_VERSION
        val rawPoints = root["trackPoints"] as? List<Any?> ?: return null
        val points = ArrayList<TripTrackPoint>(rawPoints.size)
        for (item in rawPoints) {
            val ptMap = item as? Map<String, Any?> ?: return null
            val pt = mapToTrackPoint(ptMap) ?: return null
            points.add(pt)
        }
        val rawSegmentsValue = root["segments"]
        val segments: List<TripSegmentDescriptor>? = if (rawSegmentsValue == null) {
            null
        } else {
            val rawSegments = rawSegmentsValue as? List<Any?> ?: return null
            val parsedSegs = ArrayList<TripSegmentDescriptor>(rawSegments.size)
            val totalPoints = points.size.toLong()
            for (segObj in rawSegments) {
                val m = segObj as? Map<String, Any?> ?: return null
                val id = (m["id"] as? String)?.takeIf { it.isNotBlank() } ?: return null
                val startedAt = (m["startedAt"] as? Number)?.toDouble() ?: return null
                val endedAt = (m["endedAt"] as? Number)?.toDouble() ?: return null
                if (!startedAt.isFinite() || !endedAt.isFinite() || endedAt < startedAt) return null
                val startNum = (m["pointStartIndex"] as? Number)?.toLong() ?: return null
                val countNum = (m["pointCount"] as? Number)?.toLong() ?: return null
                if (startNum < 0L || countNum <= 0L || startNum > Int.MAX_VALUE.toLong() || countNum > Int.MAX_VALUE.toLong()) {
                    return null
                }
                if (startNum + countNum > totalPoints) return null
                val distanceKm = (m["distanceKm"] as? Number)?.toDouble() ?: 0.0
                val movingDurationSec = (m["movingDurationSec"] as? Number)?.toDouble() ?: 0.0
                if (!distanceKm.isFinite() || distanceKm < 0.0 || !movingDurationSec.isFinite() || movingDurationSec < 0.0) {
                    return null
                }
                val stopGap = (m["stopGapBeforeSec"] as? Number)?.toDouble()
                if (stopGap != null && (!stopGap.isFinite() || stopGap < 0.0)) return null
                parsedSegs.add(
                    TripSegmentDescriptor(
                        id = id,
                        sourceTripId = m["sourceTripId"] as? String,
                        startedAt = startedAt,
                        endedAt = endedAt,
                        pointStartIndex = startNum.toInt(),
                        pointCount = countNum.toInt(),
                        distanceKm = distanceKm,
                        movingDurationSec = movingDurationSec,
                        stopGapBeforeSec = stopGap
                    )
                )
            }
            parsedSegs
        }
        val linObj = root["editLineage"] as? Map<String, Any?>
        val editLineage = linObj?.let { m ->
            val editId = m["editId"] as? String ?: return@let null
            val kind = m["kind"] as? String ?: return@let null
            val editedAt = (m["editedAt"] as? Number)?.toDouble() ?: return@let null
            TripEditLineage(
                editId = editId,
                kind = kind,
                editedAt = editedAt,
                sourceTripIds = (m["sourceTripIds"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList(),
                siblingResultIds = (m["siblingResultIds"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList(),
                splitTimestamp = (m["splitTimestamp"] as? Number)?.toDouble(),
                partIndex = (m["partIndex"] as? Number)?.toInt(),
                restoredFromTripId = m["restoredFromTripId"] as? String
            )
        }
        return RecordedTrip(
            schemaVersion = schema,
            summary = summary,
            trackPoints = points,
            segments = segments,
            editLineage = editLineage
        )
    }

    @Suppress("UNCHECKED_CAST")
    private fun mapToFrozenPacket(m: Map<String, Any?>): FrozenTripArchivePacket? {
        val sessionId = m["sessionId"] as? String ?: return null
        val summaryObj = m["summary"] as? Map<String, Any?> ?: return null
        val summary = mapToSummary(summaryObj) ?: return null
        val rawTail = m["tailTrackPoints"] as? List<Any?> ?: return null
        val tail = ArrayList<SequencedTripTrackPoint>(rawTail.size)
        for (item in rawTail) {
            val itemMap = item as? Map<String, Any?> ?: return null
            val seqPt = mapToSequencedTrackPoint(itemMap) ?: return null
            tail.add(seqPt)
        }
        val lastFlushedSequence = (m["lastFlushedSequence"] as? Number)?.toInt() ?: return null
        val totalTrackPointCount = (m["totalTrackPointCount"] as? Number)?.toInt() ?: return null
        val reason = m["reason"] as? String ?: return null
        val frozenAt = (m["frozenAt"] as? Number)?.toDouble() ?: return null
        return FrozenTripArchivePacket(
            sessionId = sessionId,
            summary = summary,
            tailTrackPoints = tail,
            lastFlushedSequence = lastFlushedSequence,
            totalTrackPointCount = totalTrackPointCount,
            reason = reason,
            frozenAt = frozenAt
        )
    }

    @Suppress("UNCHECKED_CAST")
    private fun mapToSequencedTrackPoint(m: Map<String, Any?>): SequencedTripTrackPoint? {
        val seq = (m["seq"] as? Number)?.toInt() ?: return null
        val ptMap = m["point"] as? Map<String, Any?> ?: return null
        val pt = mapToTrackPoint(ptMap) ?: return null
        return SequencedTripTrackPoint(seq = seq, point = pt)
    }

    private fun mapToSummary(m: Map<String, Any?>): CustomTripArchiveSummary? {
        val id = m["id"] as? String ?: return null
        val startedAt = (m["startedAt"] as? Number)?.toDouble() ?: return null
        val endedAt = (m["endedAt"] as? Number)?.toDouble() ?: return null
        val distanceKm = (m["distanceKm"] as? Number)?.toDouble() ?: return null
        val durationSec = (m["durationSec"] as? Number)?.toDouble() ?: return null
        return CustomTripArchiveSummary(
            id = id,
            startedAt = startedAt,
            endedAt = endedAt,
            distanceKm = distanceKm,
            durationSec = durationSec,
            maxSpeedKmh = (m["maxSpeedKmh"] as? Number)?.toDouble() ?: 0.0,
            avgSpeedKmh = (m["avgSpeedKmh"] as? Number)?.toDouble() ?: 0.0,
            peakPowerWatts = (m["peakPowerWatts"] as? Number)?.toDouble() ?: 0.0,
            peakRegenWatts = (m["peakRegenWatts"] as? Number)?.toDouble() ?: 0.0,
            consumedWh = (m["consumedWh"] as? Number)?.toDouble() ?: 0.0,
            regenWh = (m["regenWh"] as? Number)?.toDouble() ?: 0.0,
            avgWhPerKm = (m["avgWhPerKm"] as? Number)?.toDouble(),
            maxCellDeltaMv = (m["maxCellDeltaMv"] as? Number)?.toInt(),
            maxCellTempC = (m["maxCellTempC"] as? Number)?.toDouble(),
            maxMosTempC = (m["maxMosTempC"] as? Number)?.toDouble(),
            archiveReason = (m["archiveReason"] as? String) ?: "manual",
            movingDurationSec = (m["movingDurationSec"] as? Number)?.toDouble(),
            movingAvgSpeedKmh = (m["movingAvgSpeedKmh"] as? Number)?.toDouble(),
            elevationGainMeters = (m["elevationGainMeters"] as? Number)?.toDouble(),
            elevationLossMeters = (m["elevationLossMeters"] as? Number)?.toDouble(),
            startSocPercent = (m["startSocPercent"] as? Number)?.toInt(),
            endSocPercent = (m["endSocPercent"] as? Number)?.toInt(),
            startVoltageV = (m["startVoltageV"] as? Number)?.toDouble(),
            endVoltageV = (m["endVoltageV"] as? Number)?.toDouble(),
            peakDischargeCurrentA = (m["peakDischargeCurrentA"] as? Number)?.toDouble(),
            peakChargeCurrentA = (m["peakChargeCurrentA"] as? Number)?.toDouble(),
            minFrontTireBar = (m["minFrontTireBar"] as? Number)?.toDouble(),
            minRearTireBar = (m["minRearTireBar"] as? Number)?.toDouble(),
            weatherText = m["weatherText"] as? String,
            ambientTempC = (m["ambientTempC"] as? Number)?.toDouble(),
            bmsConsumedAhDelta = (m["bmsConsumedAhDelta"] as? Number)?.toDouble(),
            note = m["note"] as? String,
            updatedAt = (m["updatedAt"] as? Number)?.toDouble(),
            vehicleKey = m["vehicleKey"] as? String
        )
    }

    private fun mapToTrackPoint(m: Map<String, Any?>): TripTrackPoint? {
        val ts = (m["timestamp"] as? Number)?.toDouble() ?: return null
        val lat = (m["latitude"] as? Number)?.toDouble() ?: return null
        val lon = (m["longitude"] as? Number)?.toDouble() ?: return null
        val spd = (m["speedKmh"] as? Number)?.toDouble() ?: return null
        return TripTrackPoint(
            timestamp = ts,
            latitude = lat,
            longitude = lon,
            altitudeMeters = (m["altitudeMeters"] as? Number)?.toDouble() ?: 0.0,
            speedKmh = spd,
            powerWatts = (m["powerWatts"] as? Number)?.toDouble(),
            cellDeltaMv = (m["cellDeltaMv"] as? Number)?.toInt(),
            cellDeltaSampleTimestamp = (m["cellDeltaSampleTimestamp"] as? Number)?.toDouble()?.takeIf { it.isFinite() },
            voltageV = (m["voltageV"] as? Number)?.toDouble(),
            currentA = (m["currentA"] as? Number)?.toDouble(),
            socPercent = (m["socPercent"] as? Number)?.toInt(),
            gearRaw = (m["gearRaw"] as? Number)?.toInt(),
            horizontalAccuracyMeters = (m["horizontalAccuracyMeters"] as? Number)?.toDouble()?.takeIf { it.isFinite() && it >= 0.0 }
        )
    }

    internal fun escapeJsonString(value: String): String {
        val sb = StringBuilder(value.length + 8)
        for (ch in value) {
            when (ch) {
                '\\' -> sb.append("\\\\")
                '"' -> sb.append("\\\"")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> {
                    if (ch.code < 0x20) {
                        sb.append(String.format(Locale.US, "\\u%04x", ch.code))
                    } else {
                        sb.append(ch)
                    }
                }
            }
        }
        return sb.toString()
    }

    internal fun parseJsonObjectStrict(text: String): Map<String, Any?> {
        val parsed = MiniJsonParser(text, strict = true).parseFullValue()
        @Suppress("UNCHECKED_CAST")
        return parsed as? Map<String, Any?> ?: error("Top-level JSON value must be an object")
    }

    private class MiniJsonParser(
        private val s: String,
        private val strict: Boolean = false
    ) {
        private var pos = 0

        fun parseFullValue(): Any? {
            val value = parseValue()
            skipWs()
            if (pos != s.length) error("Trailing garbage at $pos")
            return value
        }

        fun parseValue(): Any? {
            skipWs()
            if (pos >= s.length) error("Unexpected EOF")
            return when (s[pos]) {
                '{' -> parseObject()
                '[' -> parseArray()
                '"' -> parseString()
                't' -> parseLiteral("true", true)
                'f' -> parseLiteral("false", false)
                'n' -> parseLiteral("null", null)
                '-', in '0'..'9' -> parseNumber()
                else -> error("Unexpected char '${s[pos]}' at $pos")
            }
        }

        private fun parseObject(): Map<String, Any?> {
            expect('{')
            val map = LinkedHashMap<String, Any?>()
            skipWs()
            if (peek() == '}') {
                pos++
                return map
            }
            while (true) {
                skipWs()
                val key = parseString()
                skipWs()
                expect(':')
                val value = parseValue()
                if (strict && map.containsKey(key)) {
                    error("Duplicate JSON key '$key'")
                }
                map[key] = value
                skipWs()
                when (peek()) {
                    ',' -> pos++
                    '}' -> {
                        pos++
                        return map
                    }
                    else -> error("Expected ',' or '}' at $pos")
                }
            }
        }

        private fun parseArray(): List<Any?> {
            expect('[')
            val list = ArrayList<Any?>()
            skipWs()
            if (peek() == ']') {
                pos++
                return list
            }
            while (true) {
                list.add(parseValue())
                skipWs()
                when (peek()) {
                    ',' -> pos++
                    ']' -> {
                        pos++
                        return list
                    }
                    else -> error("Expected ',' or ']' at $pos")
                }
            }
        }

        private fun parseString(): String {
            expect('"')
            val sb = StringBuilder()
            while (pos < s.length) {
                val ch = s[pos++]
                when (ch) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        if (pos >= s.length) error("Unterminated escape")
                        when (val esc = s[pos++]) {
                            '"' -> sb.append('"')
                            '\\' -> sb.append('\\')
                            '/' -> sb.append('/')
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                if (pos + 4 > s.length) error("Invalid unicode escape")
                                val hex = s.substring(pos, pos + 4)
                                sb.append(hex.toInt(16).toChar())
                                pos += 4
                            }
                            else -> error("Invalid escape '\\$esc'")
                        }
                    }
                    else -> {
                        if (strict && ch.code < 0x20) {
                            error("Unescaped control char in JSON string")
                        }
                        sb.append(ch)
                    }
                }
            }
            error("Unterminated string")
        }

        private fun parseNumber(): Number {
            val start = pos
            if (peek() == '-') pos++
            val intStart = pos
            if (strict) {
                val first = peek() ?: error("Invalid JSON number at $start")
                if (first == '0') {
                    pos++
                    if (pos < s.length && s[pos] in '0'..'9') {
                        error("Leading zero in JSON number at $start")
                    }
                } else if (first in '1'..'9') {
                    while (pos < s.length && s[pos] in '0'..'9') pos++
                } else {
                    error("Invalid JSON number at $start")
                }
            } else {
                while (pos < s.length && s[pos] in '0'..'9') pos++
            }
            if (pos == intStart) error("Invalid JSON number at $start")
            var isFloat = false
            if (pos < s.length && s[pos] == '.') {
                isFloat = true
                pos++
                val fracStart = pos
                while (pos < s.length && s[pos] in '0'..'9') pos++
                if (strict && pos == fracStart) error("Missing fractional digits in JSON number at $start")
            }
            if (pos < s.length && (s[pos] == 'e' || s[pos] == 'E')) {
                isFloat = true
                pos++
                if (pos < s.length && (s[pos] == '+' || s[pos] == '-')) pos++
                val expStart = pos
                while (pos < s.length && s[pos] in '0'..'9') pos++
                if (strict && pos == expStart) error("Missing exponent digits in JSON number at $start")
            }
            val token = s.substring(start, pos)
            return if (isFloat) {
                val d = token.toDouble()
                if (strict && !d.isFinite()) error("Non-finite JSON number '$token'")
                d
            } else {
                token.toLongOrNull() ?: run {
                    val d = token.toDouble()
                    if (strict && !d.isFinite()) error("Non-finite JSON number '$token'")
                    d
                }
            }
        }

        private fun parseLiteral(lit: String, value: Any?): Any? {
            if (!s.startsWith(lit, pos)) error("Expected '$lit' at $pos")
            pos += lit.length
            return value
        }

        private fun expect(ch: Char) {
            if (pos >= s.length || s[pos] != ch) error("Expected '$ch' at $pos")
            pos++
        }

        private fun peek(): Char? = if (pos < s.length) s[pos] else null

        private fun skipWs() {
            while (pos < s.length && s[pos].isWhitespace()) pos++
        }
    }
}
