package com.ninebotfighterhud.app.core.navigation

import com.ninebotfighterhud.app.core.models.GeoCoordinate
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

object CoordinateTransform {
    private const val A = 6378245.0
    private const val EE = 0.00669342162296594323
    private const val EARTH_RADIUS_METERS = 6_371_000.0

    fun isOutsideChina(coord: GeoCoordinate): Boolean =
        coord.longitude < 72.004 || coord.longitude > 137.8347 ||
            coord.latitude < 0.8293 || coord.latitude > 55.8271

    fun wgs84ToGCJ02(wgs: GeoCoordinate): GeoCoordinate {
        if (isOutsideChina(wgs)) return wgs
        val dLat = transformLat(wgs.longitude - 105.0, wgs.latitude - 35.0)
        val dLng = transformLng(wgs.longitude - 105.0, wgs.latitude - 35.0)
        val radLat = wgs.latitude / 180.0 * PI
        var magic = sin(radLat)
        magic = 1.0 - EE * magic * magic
        val sqrtMagic = sqrt(magic)
        val mgLat = wgs.latitude + (dLat * 180.0) / ((A * (1.0 - EE)) / (magic * sqrtMagic) * PI)
        val mgLng = wgs.longitude + (dLng * 180.0) / (A / sqrtMagic * cos(radLat) * PI)
        return GeoCoordinate(mgLat, mgLng)
    }

    fun gcj02ToWGS84(gcj: GeoCoordinate): GeoCoordinate {
        if (isOutsideChina(gcj)) return gcj
        val shifted = wgs84ToGCJ02(gcj)
        return GeoCoordinate(
            latitude = gcj.latitude * 2.0 - shifted.latitude,
            longitude = gcj.longitude * 2.0 - shifted.longitude
        )
    }

    private fun transformLat(x: Double, y: Double): Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * PI) + 20.0 * sin(2.0 * x * PI)) * 2.0 / 3.0
        ret += (20.0 * sin(y * PI) + 40.0 * sin(y / 3.0 * PI)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * PI) + 320.0 * sin(y * PI / 30.0)) * 2.0 / 3.0
        return ret
    }

    private fun transformLng(x: Double, y: Double): Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * PI) + 20.0 * sin(2.0 * x * PI)) * 2.0 / 3.0
        ret += (20.0 * sin(x * PI) + 40.0 * sin(x / 3.0 * PI)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * PI) + 300.0 * sin(x / 30.0 * PI)) * 2.0 / 3.0
        return ret
    }

    fun distanceMeters(from: GeoCoordinate, to: GeoCoordinate): Double {
        val dLat = (to.latitude - from.latitude) * PI / 180.0
        val dLng = (to.longitude - from.longitude) * PI / 180.0
        val lat1 = from.latitude * PI / 180.0
        val lat2 = to.latitude * PI / 180.0
        val sinLat = sin(dLat / 2.0)
        val sinLng = sin(dLng / 2.0)
        val h = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLng * sinLng
        return 2.0 * EARTH_RADIUS_METERS * asin(min(1.0, sqrt(h)))
    }

    fun bearingDegrees(from: GeoCoordinate, to: GeoCoordinate): Double {
        val lat1 = from.latitude * PI / 180.0
        val lat2 = to.latitude * PI / 180.0
        val dLng = (to.longitude - from.longitude) * PI / 180.0
        val y = sin(dLng) * cos(lat2)
        val x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLng)
        val deg = atan2(y, x) * 180.0 / PI
        return (deg + 360.0) % 360.0
    }

    fun localOffsetMeters(origin: GeoCoordinate, point: GeoCoordinate): Pair<Double, Double> {
        val latRad = origin.latitude * PI / 180.0
        val north = (point.latitude - origin.latitude) * 111_132.92
        val east = (point.longitude - origin.longitude) * 111_319.49 * cos(latRad)
        return east to north
    }

    fun distanceToSegment(
        point: GeoCoordinate,
        start: GeoCoordinate,
        end: GeoCoordinate
    ): Pair<Double, Double> {
        val (pe, pn) = localOffsetMeters(start, point)
        val (ve, vn) = localOffsetMeters(start, end)
        val lenSq = ve * ve + vn * vn
        if (lenSq < 1e-6) return hypot(pe, pn) to 0.0
        val t = min(1.0, max(0.0, (pe * ve + pn * vn) / lenSq))
        val projE = ve * t
        val projN = vn * t
        return hypot(pe - projE, pn - projN) to t
    }

    fun tileCoordinates(coord: GeoCoordinate, zoom: Int): Pair<Double, Double> {
        val safeZoom = zoom.coerceIn(0, 22)
        val n = 2.0.pow(safeZoom)
        val safeLng = if (coord.longitude.isFinite()) coord.longitude.coerceIn(-180.0, 180.0) else 0.0
        val safeLat = if (coord.latitude.isFinite()) coord.latitude.coerceIn(-85.0511, 85.0511) else 0.0
        val x = (safeLng + 180.0) / 360.0 * n
        val latRad = safeLat * PI / 180.0
        val y = (1.0 - ln(tan(latRad) + 1.0 / cos(latRad)) / PI) / 2.0 * n
        return x to y
    }

    fun metersPerPixel(latitude: Double, zoom: Int): Double {
        val safeLat = if (latitude.isFinite()) latitude.coerceIn(-85.0511, 85.0511) else 0.0
        return 156_543.03392 * cos(safeLat * PI / 180.0) / 2.0.pow(zoom.coerceIn(0, 22))
    }
}
