import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import NavHUDCore
import UIKit

/// 基于系统 MapKit（国内底层高德数据）的高清现代底图快照服务。
/// 特点：免 Key、免商业授权、原生深浅色抗锯齿路网与建筑轮廓、1400×1400 高清输出。
/// 坐标系约定：输入 WGS-84（供 MapKit 内部对齐国内底图），输出 `MapTileSnapshot.centerGCJ02` 与实测 `metersPerPixel`，
/// 确保与高德 GCJ-02 导航路线 100% 精准贴合。
final class AppleMapSnapshotService: @unchecked Sendable {
    private struct CacheEntry {
        let key: String
        let snapshot: MapTileSnapshot
    }

    private let lock = NSLock()
    private var snapshotLRU: [CacheEntry] = []
    private let maxCacheCount = 4
    private var failedCooldown: [String: TimeInterval] = [:]
    private let snapshotQueue = DispatchQueue(label: "com.ninebotfighterhud.applemap.snapshot", qos: .userInitiated)

    /// 生成 700×700 pt @ 2x（1400×1400 px）的高清现代街道底图快照。
    /// `spanMeters = 760` 对应 ~0.54 m/px，全屏 1:1 渲染无拉伸且 360° 旋转零露边。
    func fetchModernStreetSnapshot(
        centerWGS84: GeoCoordinate,
        lightMode: Bool
    ) async -> MapTileSnapshot? {
        guard centerWGS84.isValid else { return nil }

        let centerGCJ02 = CoordinateTransform.wgs84ToGCJ02(centerWGS84)
        // 按约 45 米网格量化缓存 key，避免静止 GPS 漂移重复拉图
        let qLat = Int((centerWGS84.latitude * 2500.0).rounded())
        let qLon = Int((centerWGS84.longitude * 2500.0).rounded())
        let cacheKey = "\(lightMode ? "L" : "D")_\(qLat)_\(qLon)"
        let now = ProcessInfo.processInfo.systemUptime

        if let hit = lookupCache(key: cacheKey) {
            return hit
        }
        if isInCooldown(key: cacheKey, now: now) {
            return nil
        }

        let pointSize = CGSize(width: 700, height: 700)
        let renderScale: CGFloat = 2.0
        let spanMeters: CLLocationDistance = 760.0
        let centerCL = CLLocationCoordinate2D(latitude: centerWGS84.latitude, longitude: centerWGS84.longitude)

        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: centerCL,
            latitudinalMeters: spanMeters,
            longitudinalMeters: spanMeters
        )
        options.size = pointSize
        options.scale = renderScale
        options.showsBuildings = true
        options.traitCollection = UITraitCollection(userInterfaceStyle: lightMode ? .light : .dark)

        if #available(iOS 17.0, *) {
            let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
            config.pointOfInterestFilter = .excludingAll
            config.showsTraffic = false
            options.preferredConfiguration = config
        } else {
            options.mapType = .standard
            options.pointOfInterestFilter = .excludingAll
        }

        let snapshotter = MKMapSnapshotter(options: options)
        let mkSnapshot: MKMapSnapshotter.Snapshot? = await withCheckedContinuation { continuation in
            snapshotter.start(with: snapshotQueue) { snapshot, _ in
                continuation.resume(returning: snapshot)
            }
        }

        guard let mkSnapshot, let cgImage = mkSnapshot.image.cgImage else {
            markFailed(key: cacheKey, until: ProcessInfo.processInfo.systemUptime + 6.0)
            return nil
        }

        let actualScale = Double(max(1.0, mkSnapshot.image.scale))
        let mpp = measureMetersPerPixel(
            snapshot: mkSnapshot,
            centerWGS84: centerWGS84,
            imagePixelWidth: cgImage.width,
            imageScale: actualScale,
            fallbackSpanMeters: spanMeters
        )

        // 全屏 pureMap 骑行者 (492,306) 到最远画布角 (0,0) 约 579px；
        // 1400px 半径 700px -> 安全平移余量 ~120px（约 65m），旋转任意角度均不露边
        let halfCanvasPx = Double(cgImage.width) * 0.5
        let safePanRadiusPx = max(40.0, halfCanvasPx - 580.0)
        let result = MapTileSnapshot(
            image: cgImage,
            centerGCJ02: centerGCJ02,
            zoom: 17,
            metersPerPixel: mpp,
            safePanRadiusMeters: safePanRadiusPx * mpp
        )
        storeCache(key: cacheKey, snapshot: result)
        return result
    }

    /// 用 `snapshot.point(for:)` 实测真实像素比例尺，确保路线折线与道路像素级贴合
    private func measureMetersPerPixel(
        snapshot: MKMapSnapshotter.Snapshot,
        centerWGS84: GeoCoordinate,
        imagePixelWidth: Int,
        imageScale: Double,
        fallbackSpanMeters: Double
    ) -> Double {
        let fallback = fallbackSpanMeters / Double(max(1, imagePixelWidth))
        let cosLat = max(0.2, cos(centerWGS84.latitude * .pi / 180.0))
        let deltaLon = 100.0 / (111_320.0 * cosLat)
        let c0 = CLLocationCoordinate2D(latitude: centerWGS84.latitude, longitude: centerWGS84.longitude)
        let c1 = CLLocationCoordinate2D(latitude: centerWGS84.latitude, longitude: centerWGS84.longitude + deltaLon)
        let p0 = snapshot.point(for: c0)
        let p1 = snapshot.point(for: c1)
        let distPx = hypot(Double(p1.x - p0.x), Double(p1.y - p0.y)) * imageScale
        guard distPx.isFinite, distPx > 10.0 else { return fallback }
        let measured = 100.0 / distPx
        guard measured.isFinite, measured >= 0.15, measured <= 3.0 else { return fallback }
        return measured
    }

    private func lookupCache(key: String) -> MapTileSnapshot? {
        lock.withLock {
            guard let idx = snapshotLRU.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = snapshotLRU.remove(at: idx)
            snapshotLRU.append(entry)
            return entry.snapshot
        }
    }

    private func isInCooldown(key: String, now: TimeInterval) -> Bool {
        lock.withLock {
            if let until = failedCooldown[key], now < until { return true }
            return false
        }
    }

    private func markFailed(key: String, until: TimeInterval) {
        lock.withLock {
            failedCooldown[key] = until
            if failedCooldown.count > 32 { failedCooldown.removeAll(keepingCapacity: true) }
        }
    }

    private func storeCache(key: String, snapshot: MapTileSnapshot) {
        lock.withLock {
            snapshotLRU.removeAll { $0.key == key }
            snapshotLRU.append(CacheEntry(key: key, snapshot: snapshot))
            if snapshotLRU.count > maxCacheCount {
                snapshotLRU.removeFirst(snapshotLRU.count - maxCacheCount)
            }
            failedCooldown.removeValue(forKey: key)
        }
    }
}
