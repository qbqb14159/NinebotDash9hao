// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * A single downsampled GPS + telemetry point stored in a recorded ride track.
 * Sampled at >= 1 Hz or >= 5 m displacement by [CustomRideSessionHub].
 */
data class TripTrackPoint(
    val timestamp: Double,
    val latitude: Double,
    val longitude: Double,
    val altitudeMeters: Double = 0.0,
    val speedKmh: Double,
    val powerWatts: Double? = null,
    val cellDeltaMv: Int? = null
)

/**
 * Complete persisted ride record (summary + downsampled trajectory).
 * Exact 1:1 port of iOS `RecordedTrip`.
 */
data class RecordedTrip(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val summary: CustomTripArchiveSummary,
    val trackPoints: List<TripTrackPoint>
) {
    val id: String get() = summary.id

    companion object {
        const val CURRENT_SCHEMA_VERSION: Int = 1
    }
}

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
        sb.append("  </metadata>\n")
        sb.append("  <trk>\n")
        sb.append("    <name>").append(name).append("</name>\n")
        sb.append("    <trkseg>\n")

        for (pt in trip.trackPoints) {
            if (!TripGeoMath.isValidCoordinate(pt.latitude, pt.longitude)) continue
            sb.append("      <trkpt lat=\"").append(fmt(pt.latitude, 6))
                .append("\" lon=\"").append(fmt(pt.longitude, 6)).append("\">\n")
            if (pt.altitudeMeters.isFinite()) {
                sb.append("        <ele>").append(fmt(pt.altitudeMeters, 1)).append("</ele>\n")
            }
            sb.append("        <time>").append(iso8601UTC(pt.timestamp)).append("</time>\n")
            sb.append("        <extensions>\n")
            val safeSpeed = if (pt.speedKmh.isFinite()) max(0.0, pt.speedKmh) else 0.0
            sb.append("          <nd:speed_kmh>").append(fmt(safeSpeed, 2)).append("</nd:speed_kmh>\n")
            val power = pt.powerWatts
            if (power != null && power.isFinite()) {
                sb.append("          <nd:power_w>").append(fmt(power, 1)).append("</nd:power_w>\n")
            }
            val delta = pt.cellDeltaMv
            if (delta != null && delta >= 0) {
                sb.append("          <nd:cell_delta_mv>").append(delta).append("</nd:cell_delta_mv>\n")
            }
            sb.append("        </extensions>\n")
            sb.append("      </trkpt>\n")
        }

        sb.append("    </trkseg>\n")
        sb.append("  </trk>\n")
        sb.append("</gpx>\n")
        return sb.toString()
    }

    fun makeCSV(trip: RecordedTrip): String {
        val sb = StringBuilder(trip.trackPoints.size * 96 + 96)
        sb.append("timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv\n")

        for (pt in trip.trackPoints) {
            if (!TripGeoMath.isValidCoordinate(pt.latitude, pt.longitude)) continue
            val iso = iso8601UTC(pt.timestamp)
            val unix = if (pt.timestamp.isFinite()) fmt(pt.timestamp, 3) else "0.000"
            val lat = fmt(pt.latitude, 6)
            val lon = fmt(pt.longitude, 6)
            val alt = if (pt.altitudeMeters.isFinite()) fmt(pt.altitudeMeters, 1) else ""
            val spd = if (pt.speedKmh.isFinite()) fmt(max(0.0, pt.speedKmh), 2) else "0.00"
            val pwr = pt.powerWatts?.takeIf { it.isFinite() }?.let { fmt(it, 1) } ?: ""
            val dmv = pt.cellDeltaMv?.let { max(0, it).toString() } ?: ""
            sb.append(iso).append(',')
                .append(unix).append(',')
                .append(lat).append(',')
                .append(lon).append(',')
                .append(alt).append(',')
                .append(spd).append(',')
                .append(pwr).append(',')
                .append(dmv).append('\n')
        }
        return sb.toString()
    }
}

/**
 * Per-trip JSON file store for the Riding Blackbox (#6).
 * Pure Kotlin JSON codec (zero `org.json` dependency so JVM unit tests run reliably).
 */
class TripRecorderStore(
    val storageDir: File,
    minimumDistanceKm: Double = DEFAULT_MINIMUM_DISTANCE_KM
) {
    private val lock = Any()
    private val minDistanceKm: Double = max(0.0, minimumDistanceKm)

    /** Persists a [RecordedTrip] atomically. Returns `null` if shorter than [minDistanceKm]. */
    fun save(trip: RecordedTrip, bypassMinimumDistance: Boolean = false): File? {
        if (!bypassMinimumDistance && trip.summary.distanceKm < minDistanceKm) {
            return null
        }
        return synchronized(lock) {
            if (!storageDir.exists()) {
                storageDir.mkdirs()
            }
            val target = fileForTripLocked(trip.summary)
            val json = TripJsonCodec.encodeRecordedTrip(trip)
            writeAtomically(target, json)
            target
        }
    }

    /**
     * Loads all valid recorded trips sorted newest-first.
     * Gracefully upgrades legacy Stage-1 summary-only JSON files (`trackPoints = emptyList()`)
     * and skips corrupted files.
     */
    fun loadAll(): List<RecordedTrip> = synchronized(lock) {
        val files = storageDir.listFiles { f -> f.isFile && f.extension.equals("json", ignoreCase = true) }
            ?: return@synchronized emptyList()
        val trips = mutableListOf<RecordedTrip>()
        for (file in files) {
            val text = runCatching { file.readText(Charsets.UTF_8) }.getOrNull() ?: continue
            val parsed = TripJsonCodec.decodeRecordedTripOrLegacy(text) ?: continue
            trips.add(parsed)
        }
        trips.sortByDescending { it.summary.startedAt }
        trips
    }

    /** Deletes the trip matching [tripId] from disk. */
    fun delete(tripId: String) {
        synchronized(lock) {
            val files = storageDir.listFiles { f -> f.isFile && f.extension.equals("json", ignoreCase = true) }
                ?: return@synchronized
            for (file in files) {
                val text = runCatching { file.readText(Charsets.UTF_8) }.getOrNull() ?: continue
                val parsed = TripJsonCodec.decodeRecordedTripOrLegacy(text) ?: continue
                if (parsed.id == tripId) {
                    file.delete()
                    return@synchronized
                }
            }
        }
    }

    /** Deletes all stored trips. */
    fun deleteAll() {
        synchronized(lock) {
            val files = storageDir.listFiles { f -> f.isFile && f.extension.equals("json", ignoreCase = true) }
                ?: return@synchronized
            for (file in files) {
                file.delete()
            }
        }
    }

    /** Writes a GPX 1.1 file to [exportDir] and returns the file for FileProvider sharing. */
    fun exportGPXFile(trip: RecordedTrip, exportDir: File): File {
        if (!exportDir.exists()) {
            exportDir.mkdirs()
        }
        val target = File(exportDir, TripExportFormatter.suggestedFileName(trip, "gpx"))
        writeAtomically(target, TripExportFormatter.makeGPX(trip))
        return target
    }

    /** Writes a CSV file to [exportDir] and returns the file for FileProvider sharing. */
    fun exportCSVFile(trip: RecordedTrip, exportDir: File): File {
        if (!exportDir.exists()) {
            exportDir.mkdirs()
        }
        val target = File(exportDir, TripExportFormatter.suggestedFileName(trip, "csv"))
        writeAtomically(target, TripExportFormatter.makeCSV(trip))
        return target
    }

    private fun fileForTripLocked(summary: CustomTripArchiveSummary): File {
        val prefix = summary.id.take(8)
        return File(storageDir, "trip_${summary.startedAt.toLong()}_$prefix.json")
    }

    private fun writeAtomically(target: File, content: String) {
        val tmp = File(target.parentFile ?: storageDir, "${target.name}.tmp")
        tmp.writeText(content, Charsets.UTF_8)
        if (!tmp.renameTo(target)) {
            target.writeText(content, Charsets.UTF_8)
            tmp.delete()
        }
    }

    companion object {
        const val DEFAULT_MINIMUM_DISTANCE_KM: Double = 0.10
    }
}

/**
 * Lightweight, zero-dependency JSON codec for [RecordedTrip] and legacy [CustomTripArchiveSummary].
 * Avoids Android `org.json` runtime stubs in JVM unit tests.
 */
internal object TripJsonCodec {

    fun encodeRecordedTrip(trip: RecordedTrip): String {
        val sb = StringBuilder(trip.trackPoints.size * 128 + 512)
        sb.append("{\n")
        sb.append("  \"schemaVersion\": ").append(trip.schemaVersion).append(",\n")
        sb.append("  \"summary\": ")
        appendSummary(sb, trip.summary, indent = "  ")
        sb.append(",\n")
        sb.append("  \"trackPoints\": [")
        if (trip.trackPoints.isNotEmpty()) {
            sb.append('\n')
            trip.trackPoints.forEachIndexed { idx, pt ->
                sb.append("    {")
                sb.append("\"timestamp\":").append(fmtNum(pt.timestamp, 3)).append(',')
                sb.append("\"latitude\":").append(fmtNum(pt.latitude, 6)).append(',')
                sb.append("\"longitude\":").append(fmtNum(pt.longitude, 6)).append(',')
                sb.append("\"altitudeMeters\":").append(fmtNum(pt.altitudeMeters, 2)).append(',')
                sb.append("\"speedKmh\":").append(fmtNum(pt.speedKmh, 2)).append(',')
                sb.append("\"powerWatts\":").append(optNum(pt.powerWatts, 1)).append(',')
                sb.append("\"cellDeltaMv\":").append(pt.cellDeltaMv?.toString() ?: "null")
                sb.append('}')
                if (idx < trip.trackPoints.lastIndex) sb.append(',')
                sb.append('\n')
            }
            sb.append("  ")
        }
        sb.append("]\n")
        sb.append("}\n")
        return sb.toString()
    }

    private fun appendSummary(sb: StringBuilder, s: CustomTripArchiveSummary, indent: String) {
        val inner = "$indent  "
        sb.append("{\n")
        sb.append(inner).append("\"archiveReason\": ").append(escStr(s.archiveReason)).append(",\n")
        sb.append(inner).append("\"avgSpeedKmh\": ").append(fmtNum(s.avgSpeedKmh, 4)).append(",\n")
        sb.append(inner).append("\"avgWhPerKm\": ").append(optNum(s.avgWhPerKm, 4)).append(",\n")
        sb.append(inner).append("\"consumedWh\": ").append(fmtNum(s.consumedWh, 4)).append(",\n")
        sb.append(inner).append("\"distanceKm\": ").append(fmtNum(s.distanceKm, 4)).append(",\n")
        sb.append(inner).append("\"durationSec\": ").append(fmtNum(s.durationSec, 4)).append(",\n")
        sb.append(inner).append("\"endedAt\": ").append(fmtNum(s.endedAt, 4)).append(",\n")
        sb.append(inner).append("\"id\": ").append(escStr(s.id)).append(",\n")
        sb.append(inner).append("\"maxCellDeltaMv\": ").append(s.maxCellDeltaMv?.toString() ?: "null").append(",\n")
        sb.append(inner).append("\"maxCellTempC\": ").append(optNum(s.maxCellTempC, 4)).append(",\n")
        sb.append(inner).append("\"maxMosTempC\": ").append(optNum(s.maxMosTempC, 4)).append(",\n")
        sb.append(inner).append("\"maxSpeedKmh\": ").append(fmtNum(s.maxSpeedKmh, 4)).append(",\n")
        sb.append(inner).append("\"peakPowerWatts\": ").append(fmtNum(s.peakPowerWatts, 4)).append(",\n")
        sb.append(inner).append("\"peakRegenWatts\": ").append(fmtNum(s.peakRegenWatts, 4)).append(",\n")
        sb.append(inner).append("\"regenWh\": ").append(fmtNum(s.regenWh, 4)).append(",\n")
        sb.append(inner).append("\"startedAt\": ").append(fmtNum(s.startedAt, 4)).append("\n")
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

    private fun fmtNum(v: Double, digits: Int): String =
        if (v.isFinite()) String.format(Locale.US, "%.${digits}f", v) else "0.0"

    private fun optNum(v: Double?, digits: Int): String =
        if (v != null && v.isFinite()) fmtNum(v, digits) else "null"

    @Suppress("UNCHECKED_CAST")
    fun decodeRecordedTripOrLegacy(raw: String): RecordedTrip? {
        val root = runCatching { MiniJsonParser(raw).parseValue() }.getOrNull() as? Map<String, Any?>
            ?: return null

        val summaryObj = root["summary"] as? Map<String, Any?>
        if (summaryObj != null) {
            val summary = mapToSummary(summaryObj) ?: return null
            val schema = (root["schemaVersion"] as? Number)?.toInt() ?: RecordedTrip.CURRENT_SCHEMA_VERSION
            val rawPoints = root["trackPoints"] as? List<Any?> ?: emptyList()
            val points = rawPoints.mapNotNull { item ->
                (item as? Map<String, Any?>)?.let { mapToTrackPoint(it) }
            }
            return RecordedTrip(schemaVersion = schema, summary = summary, trackPoints = points)
        }

        // Legacy Stage-1 summary-only JSON fallback
        val legacySummary = mapToSummary(root) ?: return null
        return RecordedTrip(
            schemaVersion = RecordedTrip.CURRENT_SCHEMA_VERSION,
            summary = legacySummary,
            trackPoints = emptyList()
        )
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
            archiveReason = (m["archiveReason"] as? String) ?: "manual"
        )
    }

    private fun mapToTrackPoint(m: Map<String, Any?>): TripTrackPoint? {
        val ts = (m["timestamp"] as? Number)?.toDouble() ?: return null
        val lat = (m["latitude"] as? Number)?.toDouble() ?: return null
        val lon = (m["longitude"] as? Number)?.toDouble() ?: return null
        return TripTrackPoint(
            timestamp = ts,
            latitude = lat,
            longitude = lon,
            altitudeMeters = (m["altitudeMeters"] as? Number)?.toDouble() ?: 0.0,
            speedKmh = (m["speedKmh"] as? Number)?.toDouble() ?: 0.0,
            powerWatts = (m["powerWatts"] as? Number)?.toDouble(),
            cellDeltaMv = (m["cellDeltaMv"] as? Number)?.toInt()
        )
    }

    private class MiniJsonParser(private val s: String) {
        private var pos = 0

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
                    else -> sb.append(ch)
                }
            }
            error("Unterminated string")
        }

        private fun parseNumber(): Number {
            val start = pos
            if (peek() == '-') pos++
            while (pos < s.length && s[pos] in '0'..'9') pos++
            var isFloat = false
            if (pos < s.length && s[pos] == '.') {
                isFloat = true
                pos++
                while (pos < s.length && s[pos] in '0'..'9') pos++
            }
            if (pos < s.length && (s[pos] == 'e' || s[pos] == 'E')) {
                isFloat = true
                pos++
                if (pos < s.length && (s[pos] == '+' || s[pos] == '-')) pos++
                while (pos < s.length && s[pos] in '0'..'9') pos++
            }
            val token = s.substring(start, pos)
            return if (isFloat) token.toDouble() else token.toLongOrNull() ?: token.toDouble()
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
