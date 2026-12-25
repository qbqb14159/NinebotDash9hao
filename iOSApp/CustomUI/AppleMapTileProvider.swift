// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import UIKit

/// iOS 系统 Apple Maps（国内底层高德数据）高清底图提供器。
/// 严格按 `QuantizedTileCell` 的 Web Mercator 覆盖跨度渲染 2x 视网膜快照，
/// 确保与 `CyclingNavigationEngine` 路线折线精准贴合。
final class AppleMapTileProvider: @unchecked Sendable {
    private let snapshotQueue = DispatchQueue(label: "com.ninebotdash9hao.applemap.snapshot", qos: .userInitiated)
    private let snapshotErrorAggregator = CustomDiagnosticAggregator(
        module: .navTile,
        eventName: "apple_tile_snapshot_errors",
        level: .warn,
        windowSec: 30.0
    )

    func fetchAppleTile(
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: MapTileStyleMode
    ) async -> CGImage? {
        let centerGcj = cell.center
        let centerWgs = Self.gcj02ToWgs84(centerGcj)
        guard abs(centerWgs.latitude) <= 85.0, abs(centerWgs.longitude) <= 180.0 else {
            return nil
        }

        // 计算 cell 在该 zoom 下对应的实际米跨度（Web Mercator: m/px = 156543.03392 * cos(lat) / 2^zoom）
        let latRad = centerWgs.latitude * .pi / 180.0
        let metersPerWorldPx = 156_543.03392804097 * cos(latRad) / pow(2.0, Double(cell.zoom))
        let spanMeters = max(120.0, metersPerWorldPx * Double(sizePx))

        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerWgs.latitude, longitude: centerWgs.longitude),
            latitudinalMeters: spanMeters,
            longitudinalMeters: spanMeters
        )
        // 输出逻辑尺寸 = sizePx × sizePx，scale = 2.0 -> 2x 高清像素
        options.size = CGSize(width: sizePx, height: sizePx)
        options.scale = 2.0
        options.showsBuildings = true
        options.traitCollection = UITraitCollection(
            userInterfaceStyle: styleMode == .originalDaylight ? .light : .dark
        )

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
        let aggregator = snapshotErrorAggregator
        let snapshot: MKMapSnapshotter.Snapshot? = await withCheckedContinuation { continuation in
            snapshotter.start(with: snapshotQueue) { snap, error in
                if let error {
                    let nsErr = error as NSError
                    aggregator.recordError(category: "\(nsErr.domain)_\(nsErr.code)")
                } else if snap == nil {
                    aggregator.recordError(category: "nil_snapshot")
                }
                continuation.resume(returning: snap)
            }
        }
        return snapshot?.image.cgImage
    }

    /// 迭代法 GCJ-02 -> WGS-84 高精度反算（误差 < 0.01m），供 MapKit 国内底图坐标对齐
    private static func gcj02ToWgs84(_ gcj: NavigationGeoPoint) -> NavigationGeoPoint {
        if GeoCoordMath.isOutOfChina(lat: gcj.latitude, lng: gcj.longitude) {
            return gcj
        }
        var wgs = gcj
        for _ in 0..<4 {
            let mapped = GeoCoordMath.wgs84ToGcj02(wgs)
            let dLat = mapped.latitude - gcj.latitude
            let dLng = mapped.longitude - gcj.longitude
            wgs = NavigationGeoPoint(latitude: wgs.latitude - dLat, longitude: wgs.longitude - dLng)
            if abs(dLat) < 1e-7 && abs(dLng) < 1e-7 {
                break
            }
        }
        return wgs
    }
}
#endif
