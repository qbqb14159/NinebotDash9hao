import CoreGraphics
import Foundation

/// 坐标转换与平面导航几何工具（WGS-84 <-> GCJ-02，高德 Web 服务必须使用 GCJ-02）
public enum CoordinateTransform {
    private static let a: Double = 6378245.0
    private static let ee: Double = 0.00669342162296594323
    private static let earthRadiusMeters: Double = 6_371_000.0

    public static func isOutsideChina(_ coord: GeoCoordinate) -> Bool {
        coord.longitude < 72.004 || coord.longitude > 137.8347 ||
        coord.latitude < 0.8293 || coord.latitude > 55.8271
    }

    /// GPS 原始 WGS-84 转高德 GCJ-02（火星坐标系）
    public static func wgs84ToGCJ02(_ wgs: GeoCoordinate) -> GeoCoordinate {
        guard !isOutsideChina(wgs) else { return wgs }
        let dLat = transformLat(x: wgs.longitude - 105.0, y: wgs.latitude - 35.0)
        let dLng = transformLng(x: wgs.longitude - 105.0, y: wgs.latitude - 35.0)
        let radLat = wgs.latitude / 180.0 * .pi
        var magic = sin(radLat)
        magic = 1.0 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        let mgLat = wgs.latitude + (dLat * 180.0) / ((a * (1.0 - ee)) / (magic * sqrtMagic) * .pi)
        let mgLng = wgs.longitude + (dLng * 180.0) / (a / sqrtMagic * cos(radLat) * .pi)
        return GeoCoordinate(latitude: mgLat, longitude: mgLng)
    }

    /// 高德 GCJ-02 转 WGS-84（单步迭代近似）
    public static func gcj02ToWGS84(_ gcj: GeoCoordinate) -> GeoCoordinate {
        guard !isOutsideChina(gcj) else { return gcj }
        let shifted = wgs84ToGCJ02(gcj)
        return GeoCoordinate(
            latitude: gcj.latitude * 2.0 - shifted.latitude,
            longitude: gcj.longitude * 2.0 - shifted.longitude
        )
    }

    private static func transformLat(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * .pi) + 320.0 * sin(y * .pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    private static func transformLng(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi)) * 2.0 / 3.0
        return ret
    }

    /// Haversine 球面距离（米）
    public static func distanceMeters(from a: GeoCoordinate, to b: GeoCoordinate) -> Double {
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLng = (b.longitude - a.longitude) * .pi / 180.0
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let sinLat = sin(dLat / 2.0)
        let sinLng = sin(dLng / 2.0)
        let h = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLng * sinLng
        return 2.0 * earthRadiusMeters * asin(min(1.0, sqrt(h)))
    }

    /// 方位角（0..<360°，正北为 0，顺时针）
    public static func bearingDegrees(from a: GeoCoordinate, to b: GeoCoordinate) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLng = (b.longitude - a.longitude) * .pi / 180.0
        let y = sin(dLng) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLng)
        let deg = atan2(y, x) * 180.0 / .pi
        return (deg + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    /// 局部切平面 ENU 偏移（东向 dx 米，北向 dy 米）
    public static func localOffsetMeters(from origin: GeoCoordinate, to point: GeoCoordinate) -> (east: Double, north: Double) {
        let latRad = origin.latitude * .pi / 180.0
        let north = (point.latitude - origin.latitude) * 111_132.92
        let east = (point.longitude - origin.longitude) * 111_319.49 * cos(latRad)
        return (east, north)
    }

    /// 点到线段的最短距离（米）及线段内插值参数 t in [0, 1]
    public static func distanceToSegment(
        point: GeoCoordinate,
        start: GeoCoordinate,
        end: GeoCoordinate
    ) -> (distance: Double, t: Double) {
        let p = localOffsetMeters(from: start, to: point)
        let v = localOffsetMeters(from: start, to: end)
        let lenSq = v.east * v.east + v.north * v.north
        if lenSq < 1e-6 {
            return (hypot(p.east, p.north), 0)
        }
        let t = min(1.0, max(0.0, (p.east * v.east + p.north * v.north) / lenSq))
        let projE = v.east * t
        let projN = v.north * t
        return (hypot(p.east - projE, p.north - projN), t)
    }

    /// Web Mercator 瓦片坐标（用于暗黑街景底图瓦片加载与精准对齐）
    public static func tileCoordinates(for coord: GeoCoordinate, zoom: Int) -> (x: Double, y: Double) {
        let safeZoom = min(max(0, zoom), 22)
        let n = pow(2.0, Double(safeZoom))
        let safeLng = coord.longitude.isFinite ? min(max(coord.longitude, -180.0), 180.0) : 0.0
        let safeLat = coord.latitude.isFinite ? min(max(coord.latitude, -85.0511), 85.0511) : 0.0
        let x = (safeLng + 180.0) / 360.0 * n
        let latRad = safeLat * .pi / 180.0
        let y = (1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / .pi) / 2.0 * n
        return (x, y)
    }

    public static func metersPerPixel(latitude: Double, zoom: Int) -> Double {
        let safeLat = latitude.isFinite ? min(max(latitude, -85.0511), 85.0511) : 0.0
        return 156_543.03392 * cos(safeLat * .pi / 180.0) / pow(2.0, Double(min(max(0, zoom), 22)))
    }
}
