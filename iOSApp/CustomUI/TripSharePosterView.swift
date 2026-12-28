// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import MapKit
import SwiftUI
import UIKit

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Phase 7: Share poster generator with privacy masking (hide start/end 300m, hide exact time, hide device/note).
struct TripSharePosterView: View {
    let trip: RecordedTrip
    let metadata: RideTripSidecarMetadata
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var customStore: CustomFeatureStore = .shared

    @State private var showMapBackdrop = true
    @State private var maskStartEndRegion = true
    @State private var hideExactTimestamp = false
    @State private var hideDeviceAndNote = false
    @State private var backdropState = TripSharePosterBackdropStateMachine()
    @State private var retryNonce = 0
    @State private var mapSnapshotImage: UIImage?
    @State private var mapSnapshotSegments: [[CGPoint]] = []
    @State private var showMapFailedExportConfirm = false
    @State private var showPrivacyZonesSheet = false
    @State private var shareURL: CustomShareableURL?
    @State private var renderError: String?

    private var resolvedPrivacyPolicy: Result<PrivacyMaskingPolicy, PrivacyZoneStoreError> {
        _ = customStore.privacyZonesRevision
        return PrivacyZoneStore.shared.makePolicy(
            maskStartEndRegion: maskStartEndRegion,
            startEndRadiusMeters: 300.0
        )
    }

    private var isPrivacyStorageUnhealthy: Bool {
        if case .failure = resolvedPrivacyPolicy { return true }
        return false
    }

    private var enabledCustomZoneCount: Int {
        if case .success(let policy) = resolvedPrivacyPolicy {
            return policy.enabledCustomZones.count
        }
        return 0
    }

    private struct MaskKey: Equatable, Sendable {
        let points: [TripTrackPoint]
        let policy: PrivacyMaskingPolicy?
    }

    private struct MaskedRoute: Sendable {
        let key: MaskKey
        let segments: [[(Double, Double)]]
        let isEntireRouteHidden: Bool

        init(key: MaskKey) {
            self.key = key
            let result = key.policy.map { RideSharePrivacyHelper.maskedTrackSegments(from: key.points, policy: $0) }
            segments = result?.coordinateSegments ?? []
            isEntireRouteHidden = result?.isEntireRouteHidden ?? true
        }
    }

    private struct SnapshotKey: Equatable {
        let mask: MaskKey
        let showMap: Bool
        let retry: Int
    }

    @State private var maskedRoute: MaskedRoute?

    private var maskKey: MaskKey {
        MaskKey(points: trip.trackPoints, policy: try? resolvedPrivacyPolicy.get())
    }

    private var snapshotKey: SnapshotKey {
        SnapshotKey(mask: maskKey, showMap: showMapBackdrop, retry: retryNonce)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    posterCanvas
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("海报样式与隐私选项")
                            .font(.subheadline.weight(.semibold))
                        Toggle("显示地图底图", isOn: $showMapBackdrop)
                        if showMapBackdrop, let failMsg = backdropState.failureMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text(failMsg)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("重试") {
                                    retryNonce &+= 1
                                }
                                .font(.caption.weight(.semibold))
                            }
                            .padding(.vertical, 2)
                        }
                        Toggle("隐藏起终点 300m 敏感区域", isOn: $maskStartEndRegion)
                        Toggle("隐藏精确出发时间（仅保留日期）", isOn: $hideExactTimestamp)
                        Toggle("隐藏车辆配置与备注信息", isOn: $hideDeviceAndNote)
                        Divider()
                        HStack(spacing: 8) {
                            Image(systemName: isPrivacyStorageUnhealthy ? "exclamationmark.shield.fill" : "shield.lefthalf.filled")
                                .foregroundStyle(isPrivacyStorageUnhealthy ? .orange : .cyan)
                            VStack(alignment: .leading, spacing: 2) {
                                if isPrivacyStorageUnhealthy {
                                    Text("隐私区域配置异常（已自动隐藏轨迹，防止误泄露）")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.orange)
                                } else if enabledCustomZoneCount > 0 {
                                    Text("已叠加 \(enabledCustomZoneCount) 个自定义隐私区域（不暴露区域名称与坐标）")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("未启用自定义隐私区域，仅按起终点设置脱敏")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("管理") {
                                showPrivacyZonesSheet = true
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    .font(.subheadline)
                    .padding(14)
                    .customNativeCard()

                    Button {
                        handleExportTap()
                    } label: {
                        HStack(spacing: 8) {
                            if backdropState.exportReadiness == .loadingMap {
                                ProgressView()
                                    .tint(.white)
                                Text("地图底图加载中…")
                            } else {
                                Image(systemName: "square.and.arrow.up")
                                Text("生成高清海报并分享")
                            }
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(maskedRoute?.key != maskKey || backdropState.exportReadiness == .loadingMap)
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("生成骑行海报")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(item: $shareURL) { item in
                CustomActivityShareSheet(item: item)
            }
            .sheet(isPresented: $showPrivacyZonesSheet) {
                NavigationStack {
                    PrivacyZonesView(customStore: customStore)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("完成") { showPrivacyZonesSheet = false }
                            }
                        }
                }
            }
            .alert("地图底图未加载成功", isPresented: $showMapFailedExportConfirm) {
                Button("重试加载底图") {
                    retryNonce &+= 1
                }
                Button("仅导出纯色矢量版") {
                    showMapBackdrop = false
                    exportPosterPNG()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("\(backdropState.failureMessage ?? "当前网络不可用")。是否重试加载底图，或切换为纯色矢量版继续导出？")
            }
            .alert("生成失败", isPresented: Binding(get: { renderError != nil }, set: { if !$0 { renderError = nil } })) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(renderError ?? "")
            }
            .task(id: snapshotKey) {
                await refreshMapSnapshot()
            }
        }
    }

    private var posterCanvas: some View {
        // Never display a previous policy's route or snapshot while a replacement is pending.
        let route = maskedRoute?.key == maskKey ? maskedRoute : nil
        let maskedTrackSegments = route?.segments ?? []
        let s = trip.summary
        let dateStr: String = {
            let df = DateFormatter()
            df.locale = Locale(identifier: "zh_CN")
            df.dateFormat = hideExactTimestamp ? "yyyy 年 MM 月 dd 日" : "yyyy/MM/dd HH:mm"
            return df.string(from: Date(timeIntervalSince1970: s.startedAt))
        }()

        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("九号仪表投屏 · 骑行复盘")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.cyan)
                    Text(dateStr)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
                if maskStartEndRegion || enabledCustomZoneCount > 0 || isPrivacyStorageUnhealthy {
                    Text(enabledCustomZoneCount > 0 ? "隐私区域已脱敏" : "起终点已脱敏")
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(.white.opacity(0.8))
                }
            }

            // Map backdrop + segmented vector route (never bridges masked gaps and never falls back to unmasked short route)
            ZStack {
                if !maskedTrackSegments.isEmpty {
                    if showMapBackdrop,
                       backdropState.canDisplayMapBackdrop,
                       let snapImg = mapSnapshotImage,
                       mapSnapshotSegments.count == maskedTrackSegments.count,
                       zip(mapSnapshotSegments, maskedTrackSegments).allSatisfy({ $0.count == $1.count }) {
                        Image(uiImage: snapImg)
                            .resizable()
                            .frame(width: 320, height: 180)
                        Color.black.opacity(0.22)
                        PosterAlignedRouteCanvas(segments: mapSnapshotSegments)
                    } else {
                        PosterRouteCanvas(segments: maskedTrackSegments)
                        if showMapBackdrop && backdropState.isLoading {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                                Text("正在加载地图底图…")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.65), in: Capsule())
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        let isPrivacyHidden = isPrivacyStorageUnhealthy || (route?.isEntireRouteHidden ?? false) || maskStartEndRegion || enabledCustomZoneCount > 0
                        Image(systemName: isPrivacyHidden ? "eye.slash.fill" : "location.slash")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.6))
                        Text(
                            isPrivacyStorageUnhealthy
                                ? "隐私配置异常，轨迹已安全隐藏"
                                : (isPrivacyHidden
                                    ? "轨迹已完全隐藏（隐私区域脱敏保护）"
                                    : "无有效 GPS 轨迹")
                        )
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                }
            }
            .frame(width: 320, height: 180)
            .background(.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.2f", s.distanceKm))
                    .font(.system(size: 42, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                Text("km")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(TripHistoryView.formatDuration(s.durationSec))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text("骑行时长")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                }
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                posterMetric("平均车速", String(format: "%.1f km/h", s.avgSpeedKmh))
                posterMetric("最高车速", String(format: "%.1f km/h", s.maxSpeedKmh))
                posterMetric("平均能耗", s.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--")
                posterMetric("峰值功率", "\(Int(s.peakPowerWatts.rounded())) W")
                posterMetric("累计爬升", s.elevationGainMeters.map { String(format: "+%.0f m", $0) } ?? "--")
                posterMetric("最高压差", s.maxCellDeltaMv.map { "\($0) mV" } ?? "--")
            }

            if !hideDeviceAndNote {
                if let veh = metadata.vehicleSnapshotName, !veh.isEmpty {
                    Text("车辆配置：\(veh)\(metadata.batterySnapshotLabel.map { " · \($0)" } ?? "")")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                }
                if let note = s.note, !note.isEmpty {
                    Text("“\(note)”")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                }
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(
            LinearGradient(
                colors: [Color(red: 0.06, green: 0.09, blue: 0.16), Color(red: 0.11, green: 0.16, blue: 0.26)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        )
    }

    private func posterMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.6))
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @MainActor
    private func handleExportTap() {
        switch backdropState.exportReadiness {
        case .readyWithMap, .readyVectorOnly:
            exportPosterPNG()
        case .loadingMap:
            return
        case .mapFailed:
            showMapFailedExportConfirm = true
        }
    }

    @MainActor
    private func exportPosterPNG() {
        guard maskedRoute?.key == maskKey else {
            renderError = "隐私设置已变化，请稍后重新生成海报。"
            return
        }
        let renderer = ImageRenderer(content: posterCanvas)
        renderer.scale = 3.0
        guard let img = renderer.uiImage, let png = img.pngData() else {
            renderError = "无法渲染海报图像。"
            return
        }
        do {
            shareURL = try CustomShareableURL.temporaryFile(png, named: "ride_poster.png")
        } catch {
            renderError = error.localizedDescription
        }
    }

    @MainActor
    private func refreshMapSnapshot() async {
        guard !Task.isCancelled else { return }
        let key = snapshotKey
        mapSnapshotImage = nil
        mapSnapshotSegments = []
        let route: MaskedRoute
        if let cached = maskedRoute, cached.key == key.mask {
            route = cached
        } else {
            route = await Task.detached(priority: .userInitiated) { MaskedRoute(key: key.mask) }.value
            guard !Task.isCancelled, key == snapshotKey else { return }
            maskedRoute = route
        }
        let segments = route.segments
        guard let requestID = backdropState.beginRequest(
            showMapBackdrop: key.showMap,
            maskedCoordCount: segments.reduce(0) { $0 + $1.count }
        ) else {
            return
        }
        let displaySegments: [[(Double, Double)]] = segments.map { seg in
            seg.map { pt in
                let d = TripGeoMath.toDisplayCoordinate(latitude: pt.0, longitude: pt.1)
                return (d.latitude, d.longitude)
            }
        }
        guard let computedRegion = RideSharePrivacyHelper.computeMapSnapshotRegion(for: displaySegments) else {
            _ = backdropState.completeFailure(requestID: requestID, message: "轨迹坐标无效")
            return
        }

        let center = CLLocationCoordinate2D(
            latitude: computedRegion.centerLatitude,
            longitude: computedRegion.centerLongitude
        )
        let latDelta = computedRegion.latitudeDelta
        let lonDelta = computedRegion.longitudeDelta

        let snapshotSize = CGSize(width: 320, height: 180)
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
        )
        options.size = snapshotSize
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        options.pointOfInterestFilter = .excludingAll
        options.showsBuildings = false

        do {
            let snapshot = try await PosterMapLoader.load { scale in
                guard key == snapshotKey else { throw CancellationError() }
                options.scale = scale
                let snapshotter = MKMapSnapshotter(options: options)
                return try await withTaskCancellationHandler {
                    try await snapshotter.start()
                } onCancel: {
                    snapshotter.cancel()
                }
            }
            guard !Task.isCancelled, key == snapshotKey else {
                backdropState.handleCancellation(requestID: requestID)
                return
            }
            let projectedSegments: [[CGPoint]] = displaySegments.map { seg in
                seg.map {
                    snapshot.point(for: CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1))
                }
            }
            let projectedTuples: [[(Double, Double)]] = projectedSegments.map { seg in
                seg.map { (Double($0.x), Double($0.y)) }
            }
            let projectedPrivacyCircles: [RideSharePrivacyHelper.ProjectedPrivacyCircle]
            switch resolvedPrivacyPolicy {
            case .failure:
                if backdropState.completeFailure(requestID: requestID, message: "隐私区域存储异常，已安全禁用地图底图") {
                    mapSnapshotImage = nil
                    mapSnapshotSegments = []
                }
                return
            case .success(let policy):
                var circles: [RideSharePrivacyHelper.ProjectedPrivacyCircle] = []
                func appendCircle(rawLat: Double, rawLon: Double, radiusMeters: Double) {
                    guard radiusMeters > 0 else { return }
                    let latOffsetDeg = (radiusMeters / 6_371_000.0) * (180.0 / .pi)
                    let d = TripGeoMath.toDisplayCoordinate(latitude: rawLat, longitude: rawLon)
                    let centerCoord = (d.latitude, d.longitude)
                    let pCenter = snapshot.point(for: CLLocationCoordinate2D(latitude: centerCoord.0, longitude: centerCoord.1))
                    let northLat = min(89.999, centerCoord.0 + latOffsetDeg)
                    let southLat = max(-89.999, centerCoord.0 - latOffsetDeg)
                    let refLat = abs(northLat - centerCoord.0) >= abs(centerCoord.0 - southLat) ? northLat : southLat
                    let pEdge = snapshot.point(for: CLLocationCoordinate2D(latitude: refLat, longitude: centerCoord.1))
                    let radiusPts = hypot(Double(pEdge.x - pCenter.x), Double(pEdge.y - pCenter.y))
                    circles.append(RideSharePrivacyHelper.ProjectedPrivacyCircle(
                        centerX: Double(pCenter.x),
                        centerY: Double(pCenter.y),
                        radiusPoints: radiusPts
                    ))
                }
                if policy.maskStartEndRegion {
                    for rawCenterCoord in RideSharePrivacyHelper.privacyCenters(from: trip.trackPoints) {
                        appendCircle(rawLat: rawCenterCoord.0, rawLon: rawCenterCoord.1, radiusMeters: policy.startEndRadiusMeters)
                    }
                }
                for zone in policy.enabledCustomZones {
                    appendCircle(rawLat: zone.centerLatitudeWGS84, rawLon: zone.centerLongitudeWGS84, radiusMeters: zone.radiusMeters)
                }
                projectedPrivacyCircles = circles
            }
            guard RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: displaySegments,
                projectedSegments: projectedTuples,
                canvasWidth: Double(snapshotSize.width),
                canvasHeight: Double(snapshotSize.height),
                projectedPrivacyCircles: projectedPrivacyCircles
            ) else {
                if backdropState.completeFailure(requestID: requestID, message: "地图投影跨区或隐私安全校验未通过，已切换分段矢量轨迹") {
                    mapSnapshotImage = nil
                    mapSnapshotSegments = []
                }
                return
            }
            if backdropState.completeSuccess(requestID: requestID) {
                mapSnapshotImage = snapshot.image
                mapSnapshotSegments = projectedSegments
            }
        } catch {
            if Task.isCancelled || key != snapshotKey {
                backdropState.handleCancellation(requestID: requestID)
            } else if backdropState.completeFailure(requestID: requestID, message: PosterMapLoader.message(for: error)) {
                mapSnapshotImage = nil
                mapSnapshotSegments = []
            }
        }
    }
}

@MainActor
private enum PosterMapLoader {
    static func load<T>(_ snapshot: @MainActor (CGFloat) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do {
            return try await snapshot(3)
        } catch {
            let serverFailure = (error as? MKError)?.code == .serverFailure
            let networkCode = (error as? URLError)?.code
            guard serverFailure || networkCode == .timedOut || networkCode == .networkConnectionLost else {
                throw error
            }
            // Keep the same point canvas and privacy projection, but request fewer pixels.
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try Task.checkCancellation()
            return try await snapshot(2)
        }
    }

    static func message(for error: Error) -> String {
        if let mapError = error as? MKError {
            switch mapError.code {
            case .serverFailure: return "Apple 地图暂时无法提供底图，请稍后重试"
            case .loadingThrottled: return "Apple 地图请求频繁，请稍后重试"
            default: break
            }
        }
        if error is URLError {
            return "无法连接 Apple 地图，请检查网络后重试"
        }
        return "海报底图加载失败，请重试或仅导出轨迹"
    }
}

private struct PosterAlignedRouteCanvas: View {
    let segments: [[CGPoint]]

    var body: some View {
        Canvas { ctx, size in
            let validSegments = segments.filter { $0.count >= 2 }
            guard !validSegments.isEmpty else { return }
            var path = Path()
            for seg in validSegments {
                for (idx, pt) in seg.enumerated() {
                    if idx == 0 { path.move(to: pt) }
                    else { path.addLine(to: pt) }
                }
            }
            ctx.stroke(path, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 6.0, lineCap: .round, lineJoin: .round))
            ctx.stroke(path, with: .linearGradient(
                Gradient(colors: [.cyan, .blue, .orange]),
                startPoint: CGPoint(x: 0, y: size.height),
                endPoint: CGPoint(x: size.width, y: 0)
            ), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            if let start = validSegments.first?.first {
                ctx.fill(Path(ellipseIn: CGRect(x: start.x - 4, y: start.y - 4, width: 8, height: 8)), with: .color(.green))
            }
            if let end = validSegments.last?.last {
                ctx.fill(Path(ellipseIn: CGRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)), with: .color(.orange))
            }
        }
    }
}

private struct PosterRouteCanvas: View {
    let segments: [[(Double, Double)]]

    var body: some View {
        Canvas { ctx, size in
            let validSegments = RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas(
                segments.filter { $0.count >= 2 }
            )
            let allCoords = validSegments.flatMap { $0 }
            guard allCoords.count >= 2 else { return }
            let lats = allCoords.map(\.0), lons = allCoords.map(\.1)
            guard let minLat = lats.min(), let maxLat = lats.max(),
                  let minLon = lons.min(), let maxLon = lons.max() else { return }
            let pad: CGFloat = 18
            let spanLat = max(1e-5, maxLat - minLat)
            let spanLon = max(1e-5, maxLon - minLon)
            let w = size.width - pad * 2
            let h = size.height - pad * 2
            let scale = min(w / CGFloat(spanLon), h / CGFloat(spanLat))
            let offsetX = pad + (w - CGFloat(spanLon) * scale) / 2
            let offsetY = pad + (h - CGFloat(spanLat) * scale) / 2

            var path = Path()
            for seg in validSegments {
                for (idx, c) in seg.enumerated() {
                    let x = offsetX + CGFloat(c.1 - minLon) * scale
                    let y = offsetY + CGFloat(maxLat - c.0) * scale
                    if idx == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            ctx.stroke(path, with: .linearGradient(
                Gradient(colors: [.cyan, .blue, .orange]),
                startPoint: CGPoint(x: 0, y: size.height),
                endPoint: CGPoint(x: size.width, y: 0)
            ), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        }
    }
}
#endif
