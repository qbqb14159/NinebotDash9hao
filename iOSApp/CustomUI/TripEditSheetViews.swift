// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import MapKit
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

// MARK: - Trip Merge Preview Sheet

struct TripMergePreviewSheet: View {
    let selectedTrips: [RecordedTrip]
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject var extStore: RideV3ExtensionStore
    var onMerged: ((RecordedTrip) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?
    @State private var isExecuting: Bool = false

    private var preview: TripMergePreview {
        TripEditEngine.previewMerge(
            trips: selectedTrips,
            sidecarsByTripId: extStore.sidecarStore.allMetadata(),
            activeOrUnarchivedIds: customStore.tripEditCoordinator.collectActiveOrUnarchivedSessionIds()
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if !preview.conflicts.isEmpty {
                        conflictsCard(preview.conflicts)
                    }

                    summaryMetricsCard(preview)
                    segmentsTimelineCard(preview)

                    Text("合并后将使用分析引擎重算全部派生统计，不会将段间空间距离计入里程。原始行程将安全备份，支持随时撤销恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(14)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("合并行程预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .disabled(isExecuting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("确认合并") {
                        performMerge()
                    }
                    .fontWeight(.semibold)
                    .disabled(!preview.canMerge || isExecuting)
                }
            }
            .alert("合并失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func conflictsCard(_ conflicts: [TripEditConflict]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let hasBlocking = conflicts.contains(where: { $0.isBlocking })
            Label(hasBlocking ? "存在不兼容冲突（已阻止合并）" : "注意事项", systemImage: hasBlocking ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(hasBlocking ? Color.red : Color.orange)

            ForEach(conflicts) { c in
                HStack(alignment: .top, spacing: 6) {
                    Text(c.isBlocking ? "•" : "◦")
                        .foregroundStyle(c.isBlocking ? Color.red : Color.orange)
                    Text(c.message)
                        .font(.caption)
                        .foregroundStyle(.primary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .customNativeCard()
    }

    private func summaryMetricsCard(_ p: TripMergePreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("预计合并结果（\(p.orderedTrips.count) 段行程）")
                .font(.subheadline.weight(.semibold))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                statTile("预计总里程", String(format: "%.2f km", p.totalDistanceKm))
                statTile("实际骑行时间", TripHistoryView.formatDuration(p.movingDurationSec))
                statTile("总历时（含间隔）", TripHistoryView.formatDuration(p.totalElapsedDurationSec))
                statTile("中途停车 / 段间隔", "\(TripHistoryView.formatDuration(p.inSegmentStopDurationSec)) / \(TripHistoryView.formatDuration(p.betweenSegmentStopDurationSec))")
                statTile("净能耗 / 回收", String(format: "%.1f / %.1f Wh", p.netWh, p.regenWh))
                statTile("平均百公里/公里能耗", p.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--")
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func segmentsTimelineCard(_ p: TripMergePreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("按时间顺序包含的分段")
                .font(.subheadline.weight(.semibold))

            ForEach(Array(p.segments.enumerated()), id: \.offset) { idx, seg in
                if let gap = seg.stopGapBeforeSec, gap > 0.5 {
                    HStack(spacing: 6) {
                        Image(systemName: "pause.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("段间停车间隔 \(TripHistoryView.formatDuration(gap))（不计入骑行里程）")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    .padding(.vertical, 2)
                }
                HStack {
                    Text("第 \(idx + 1) 段")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(String(format: "%.2f km · %@ · %d 点", seg.distanceKm, TripHistoryView.formatDuration(seg.movingDurationSec), seg.pointCount))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func statTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func performMerge() {
        isExecuting = true
        let result = customStore.tripEditCoordinator.executeMerge(trips: selectedTrips)
        isExecuting = false
        switch result {
        case .success(let payload):
            customStore.reloadRecordedTrips()
            extStore.bumpMetadataRevision()
            onMerged?(payload.mergedTrip)
            dismiss()
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}

// MARK: - Trip Split Editor Sheet

struct TripSplitEditorSheet: View {
    let trip: RecordedTrip
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject var extStore: RideV3ExtensionStore
    var initialSplitTimestamp: TimeInterval? = nil
    var onSplitCompleted: ((RecordedTrip, RecordedTrip) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    private let playbackEngine: RidePlaybackEngine
    @State private var splitElapsedSec: TimeInterval
    @State private var errorMessage: String?
    @State private var isExecuting: Bool = false

    init(
        trip: RecordedTrip,
        customStore: CustomFeatureStore,
        extStore: RideV3ExtensionStore,
        initialSplitTimestamp: TimeInterval? = nil,
        onSplitCompleted: ((RecordedTrip, RecordedTrip) -> Void)? = nil
    ) {
        self.trip = trip
        self.customStore = customStore
        self.extStore = extStore
        self.initialSplitTimestamp = initialSplitTimestamp
        self.onSplitCompleted = onSplitCompleted
        let eng = RidePlaybackEngine(trip: trip)
        self.playbackEngine = eng
        let defaultElapsed: TimeInterval
        if let ts = initialSplitTimestamp {
            defaultElapsed = min(max(0, ts - eng.startTimestamp), eng.totalDurationSec)
        } else {
            defaultElapsed = eng.totalDurationSec * 0.5
        }
        _splitElapsedSec = State(initialValue: defaultElapsed)
    }

    private var splitTimestamp: TimeInterval {
        playbackEngine.startTimestamp + splitElapsedSec
    }

    private var preview: TripSplitPreview {
        TripEditEngine.previewSplit(
            trip: trip,
            atTimestamp: splitTimestamp,
            activeOrUnarchivedIds: customStore.tripEditCoordinator.collectActiveOrUnarchivedSessionIds()
        )
    }

    private var cursorFrame: RidePlaybackFrame {
        playbackEngine.frame(atElapsed: splitElapsedSec)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                splitPreviewMap
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                VStack(spacing: 8) {
                    HStack {
                        Text("拆分时间轴游标（可点击地图轨迹或拖动滑块）")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(TripHistoryView.formatDuration(splitElapsedSec))
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    Slider(value: $splitElapsedSec, in: 0...max(1.0, playbackEngine.totalDurationSec))
                        .tint(.orange)
                }
                .padding(12)
                .customNativeCard()

                if !preview.conflicts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(preview.conflicts) { c in
                            Label(c.message, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(c.isBlocking ? Color.red : Color.orange)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .customNativeCard()
                }

                HStack(spacing: 10) {
                    partSummaryCard(
                        title: "前段（蓝色）",
                        distanceKm: preview.firstDistanceKm,
                        durationSec: preview.firstDurationSec,
                        movingSec: preview.firstMovingDurationSec,
                        points: preview.firstPointCount,
                        tint: .blue
                    )
                    partSummaryCard(
                        title: "后段（橙色）",
                        distanceKm: preview.secondDistanceKm,
                        durationSec: preview.secondDurationSec,
                        movingSec: preview.secondMovingDurationSec,
                        points: preview.secondPointCount,
                        tint: .orange
                    )
                }

                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("拆分行程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .disabled(isExecuting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("确认拆分") {
                        performSplit()
                    }
                    .fontWeight(.semibold)
                    .disabled(!preview.canSplit || isExecuting)
                }
            }
            .alert("拆分失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    @ViewBuilder
    private var splitPreviewMap: some View {
        let firstSegs = preview.firstCoordinateSegments.map { seg in
            seg.map { pt -> CLLocationCoordinate2D in
                let d = TripGeoMath.toDisplayCoordinate(latitude: pt.latitude, longitude: pt.longitude)
                return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
            }
        }
        let secondSegs = preview.secondCoordinateSegments.map { seg in
            seg.map { pt -> CLLocationCoordinate2D in
                let d = TripGeoMath.toDisplayCoordinate(latitude: pt.latitude, longitude: pt.longitude)
                return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
            }
        }
        let cursorCoord: CLLocationCoordinate2D? = {
            if cursorFrame.hasValidCoordinate {
                let d = TripGeoMath.toDisplayCoordinate(latitude: cursorFrame.latitude, longitude: cursorFrame.longitude)
                return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
            }
            if let lat = cursorFrame.lastKnownLatitude, let lon = cursorFrame.lastKnownLongitude {
                let d = TripGeoMath.toDisplayCoordinate(latitude: lat, longitude: lon)
                return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
            }
            return nil
        }()

        if firstSegs.isEmpty && secondSegs.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("无 GPS 轨迹，将按时间轴拆分遥测数据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        } else {
            SplitInteractiveMapView(
                firstSegments: firstSegs,
                secondSegments: secondSegs,
                cursorCoord: cursorCoord,
                allTrackPoints: playbackEngine.points,
                onSelectTimestamp: { ts in
                    splitElapsedSec = min(max(0, ts - playbackEngine.startTimestamp), playbackEngine.totalDurationSec)
                }
            )
        }
    }

    private func partSummaryCard(
        title: String,
        distanceKm: Double,
        durationSec: TimeInterval,
        movingSec: TimeInterval,
        points: Int,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            Text(String(format: "%.2f km", distanceKm))
                .font(.title3.weight(.bold).monospacedDigit())
            Text("总历时 \(TripHistoryView.formatDuration(durationSec))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("骑行 \(TripHistoryView.formatDuration(movingSec)) · \(points) 点")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .customNativeCard()
    }

    private func performSplit() {
        isExecuting = true
        let result = customStore.tripEditCoordinator.executeSplit(trip: trip, atTimestamp: splitTimestamp)
        isExecuting = false
        switch result {
        case .success(let payload):
            customStore.reloadRecordedTrips()
            extStore.bumpMetadataRevision()
            onSplitCompleted?(payload.first, payload.second)
            dismiss()
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}

private final class SplitColoredPolyline: MKPolyline {
    var isFirstPart: Bool = true
}

private struct SplitInteractiveMapView: UIViewRepresentable {
    let firstSegments: [[CLLocationCoordinate2D]]
    let secondSegments: [[CLLocationCoordinate2D]]
    let cursorCoord: CLLocationCoordinate2D?
    let allTrackPoints: [TripTrackPoint]
    let onSelectTimestamp: (TimeInterval) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(allTrackPoints: allTrackPoints, onSelectTimestamp: onSelectTimestamp)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        map.addGestureRecognizer(tap)
        context.coordinator.mapView = map
        return map
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.allTrackPoints = allTrackPoints
        context.coordinator.onSelectTimestamp = onSelectTimestamp

        mapView.removeOverlays(mapView.overlays)
        var unionRect = MKMapRect.null
        for seg in firstSegments where seg.count >= 2 {
            let poly = SplitColoredPolyline(coordinates: seg, count: seg.count)
            poly.isFirstPart = true
            mapView.addOverlay(poly)
            unionRect = unionRect.isNull ? poly.boundingMapRect : unionRect.union(poly.boundingMapRect)
        }
        for seg in secondSegments where seg.count >= 2 {
            let poly = SplitColoredPolyline(coordinates: seg, count: seg.count)
            poly.isFirstPart = false
            mapView.addOverlay(poly)
            unionRect = unionRect.isNull ? poly.boundingMapRect : unionRect.union(poly.boundingMapRect)
        }
        if !context.coordinator.hasFittedRegion && !unionRect.isNull && !unionRect.isEmpty {
            context.coordinator.hasFittedRegion = true
            mapView.setVisibleMapRect(unionRect, edgePadding: UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24), animated: false)
        }
        if let cursorCoord {
            if let existing = context.coordinator.cursorAnnotation {
                existing.coordinate = cursorCoord
            } else {
                let pin = MKPointAnnotation()
                pin.coordinate = cursorCoord
                pin.title = "拆分点"
                context.coordinator.cursorAnnotation = pin
                mapView.addAnnotation(pin)
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        weak var mapView: MKMapView?
        var allTrackPoints: [TripTrackPoint]
        var onSelectTimestamp: (TimeInterval) -> Void
        var cursorAnnotation: MKPointAnnotation?
        var hasFittedRegion = false

        init(allTrackPoints: [TripTrackPoint], onSelectTimestamp: @escaping (TimeInterval) -> Void) {
            self.allTrackPoints = allTrackPoints
            self.onSelectTimestamp = onSelectTimestamp
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let mapView else { return }
            let pt = gesture.location(in: mapView)
            let tapped = mapView.convert(pt, toCoordinateFrom: mapView)
            var bestTs: TimeInterval?
            var bestDist = Double.greatestFiniteMagnitude
            for p in allTrackPoints where p.hasValidCoordinate {
                let d = TripGeoMath.toDisplayCoordinate(latitude: p.latitude, longitude: p.longitude)
                let dist = TripGeoMath.haversineMeters(lat1: tapped.latitude, lon1: tapped.longitude, lat2: d.latitude, lon2: d.longitude)
                if dist < bestDist {
                    bestDist = dist
                    bestTs = p.timestamp
                }
            }
            if let bestTs {
                onSelectTimestamp(bestTs)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? SplitColoredPolyline {
                let r = MKPolylineRenderer(polyline: poly)
                r.strokeColor = poly.isFirstPart ? .systemBlue : .systemOrange
                r.lineWidth = 4.5
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

// MARK: - Undoable Edits Sheet

struct TripUndoableEditsSheet: View {
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject var extStore: RideV3ExtensionStore
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?
    @State private var unassignedAlertMessage: String?
    @State private var showUnassignedMarkersSheet: Bool = false

    private var unassignedMarkerCount: Int {
        _ = customStore.manualMarkersRevision
        return TripManualMarkerStore.shared.unassignedMarkers().count
    }

    var body: some View {
        NavigationStack {
            List {
                if unassignedMarkerCount > 0 {
                    Section {
                        UnassignedManualMarkersBanner(count: unassignedMarkerCount) {
                            showUnassignedMarkersSheet = true
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                    }
                }

                if customStore.undoableEdits.isEmpty {
                    Text("暂无可撤销的合并或拆分操作。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(customStore.undoableEdits) { record in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.kind == .merged ? "合并行程（\(record.sourceTripIds.count) 段 → 1 段）" : "拆分行程（1 段 → \(record.resultTripIds.count) 段）")
                                    .font(.subheadline.weight(.semibold))
                                Text(Date(timeIntervalSince1970: record.createdAt).formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("撤销恢复") {
                                let res = customStore.tripEditCoordinator.undoEditWithOutcome(editId: record.editId)
                                switch res {
                                case .success(let outcome):
                                    customStore.reloadRecordedTrips()
                                    customStore.bumpManualMarkersRevision()
                                    extStore.bumpMetadataRevision()
                                    if !outcome.unassignedMarkerIds.isEmpty {
                                        unassignedAlertMessage = "已恢复 \(outcome.restoredTrips.count) 条行程，另有 \(outcome.unassignedMarkerIds.count) 个打点无法自动归属，已保留至未归属打点列表。"
                                    }
                                case .failure(let err):
                                    errorMessage = err.localizedDescription
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(.orange)
                        }
                    }
                }
            }
            .navigationTitle("撤销行程编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showUnassignedMarkersSheet) {
                UnassignedManualMarkersSheetView(customStore: customStore)
            }
            .alert("撤销失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("撤销恢复完成", isPresented: Binding(get: { unassignedAlertMessage != nil }, set: { if !$0 { unassignedAlertMessage = nil } })) {
                Button("立即查看") {
                    unassignedAlertMessage = nil
                    showUnassignedMarkersSheet = true
                }
                Button("稍后处理", role: .cancel) {
                    unassignedAlertMessage = nil
                }
            } message: {
                Text(unassignedAlertMessage ?? "")
            }
        }
    }
}
#endif
