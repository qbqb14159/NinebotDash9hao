// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import MapKit
import SwiftUI
import UIKit

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 热力着色模式（车速 / 功率）
enum TripHeatmapMode: String, CaseIterable, Identifiable {
    case speed
    case power

    var id: String { rawValue }

    var title: String {
        switch self {
        case .speed: return "车速着色"
        case .power: return "功率着色"
        }
    }
}

/// 功能 #6：骑行黑匣子行程详情页（热力轨迹复盘 + Schema v2 扩展维度 + 备注编辑 + 一键导出 GPX/CSV/JSON）
struct TripDetailView: View {
    let trip: RecordedTrip
    @ObservedObject var customStore: CustomFeatureStore
    @Environment(\.dismiss) private var dismiss

    @State private var currentTrip: RecordedTrip
    @State private var noteDraft: String
    @State private var isSavingNote = false
    @State private var noteSavedFeedback = false
    @State private var heatmapMode: TripHeatmapMode = .speed
    @State private var shareItem: CustomShareableURL?
    @State private var exportErrorMessage: String?
    @State private var confirmDelete = false

    init(trip: RecordedTrip, customStore: CustomFeatureStore) {
        self.trip = trip
        self.customStore = customStore
        _currentTrip = State(initialValue: trip)
        _noteDraft = State(initialValue: trip.summary.note ?? "")
    }

    private var summary: CustomTripArchiveSummary { currentTrip.summary }
    private var validTrackPoints: [TripTrackPoint] {
        currentTrip.trackPoints.filter { TripGeoMath.isValidCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
    }

    private var extendedV2Items: [(title: String, value: String)] {
        var items: [(String, String)] = []
        if let movingSec = summary.movingDurationSec, movingSec > 0 {
            items.append(("移动时长", TripHistoryView.formatDuration(movingSec)))
        }
        if let movingAvg = summary.movingAvgSpeedKmh, movingAvg > 0 {
            items.append(("移动均速", String(format: "%.1f km/h", movingAvg)))
        }
        if summary.elevationGainMeters != nil || summary.elevationLossMeters != nil {
            let gain = summary.elevationGainMeters.map { String(format: "+%.0f m", $0) } ?? "--"
            let loss = summary.elevationLossMeters.map { String(format: "-%.0f m", $0) } ?? "--"
            items.append(("累计爬升 / 下降", "\(gain) / \(loss)"))
        }
        if summary.startSocPercent != nil || summary.endSocPercent != nil {
            let s = summary.startSocPercent.map { "\($0)%" } ?? "--"
            let e = summary.endSocPercent.map { "\($0)%" } ?? "--"
            items.append(("起止电量 (SOC)", "\(s) → \(e)"))
        }
        if summary.startVoltageV != nil || summary.endVoltageV != nil {
            let s = summary.startVoltageV.map { String(format: "%.1fV", $0) } ?? "--"
            let e = summary.endVoltageV.map { String(format: "%.1fV", $0) } ?? "--"
            items.append(("起止电压", "\(s) → \(e)"))
        }
        if summary.peakDischargeCurrentA != nil || summary.peakChargeCurrentA != nil {
            let d = summary.peakDischargeCurrentA.map { String(format: "%.1fA", $0) } ?? "--"
            let c = summary.peakChargeCurrentA.map { String(format: "%.1fA", $0) } ?? "--"
            items.append(("峰值放电 / 回充电流", "\(d) / \(c)"))
        }
        if summary.minFrontTireBar != nil || summary.minRearTireBar != nil {
            let f = summary.minFrontTireBar.map { String(format: "%.2f", $0) } ?? "--"
            let r = summary.minRearTireBar.map { String(format: "%.2f", $0) } ?? "--"
            items.append(("最低胎压 前/后", "\(f) / \(r) Bar"))
        }
        if let ah = summary.bmsConsumedAhDelta {
            items.append(("BMS 库仑计消耗", String(format: "%.2f Ah", ah)))
        }
        if summary.weatherText != nil || summary.ambientTempC != nil {
            let w = summary.weatherText ?? ""
            let t = summary.ambientTempC.map { String(format: "%.0f℃", $0) } ?? ""
            let combined = [w, t].filter { !$0.isEmpty }.joined(separator: " ")
            if !combined.isEmpty {
                items.append(("天气 / 气温", combined))
            }
        }
        return items
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                heatmapCard
                exportActionCard
                coreRideStatsCard
                if !extendedV2Items.isEmpty {
                    extendedV2StatsCard
                }
                energyAndBatteryStatsCard
                noteEditorCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("行程复盘")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red)
                }
            }
        }
        .sheet(item: $shareItem) { item in
            CustomActivityShareSheet(items: [item.url])
        }
        .alert("导出失败", isPresented: Binding(
            get: { exportErrorMessage != nil },
            set: { if !$0 { exportErrorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { exportErrorMessage = nil }
        } message: {
            Text(exportErrorMessage ?? "")
        }
        .confirmationDialog("删除这条骑行记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                customStore.deleteRecordedTrip(id: currentTrip.id)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 1. 热力着色轨迹图

    private var heatmapCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CustomCardHeader(
                    title: "热力轨迹复盘",
                    systemImage: "map.fill",
                    trailingText: "\(validTrackPoints.count) 点",
                    tint: .blue
                )
            }

            Picker("着色模式", selection: $heatmapMode) {
                ForEach(TripHeatmapMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if validTrackPoints.count >= 2 {
                TripHeatmapMapView(
                    points: validTrackPoints,
                    mode: heatmapMode,
                    maxSpeedKmh: max(20.0, summary.maxSpeedKmh),
                    peakPowerWatts: max(1200.0, summary.peakPowerWatts)
                )
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                heatmapLegendBar
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "location.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("本趟未采集到足够的 GPS 轨迹点，以下展示遥测统计摘要。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var heatmapLegendBar: some View {
        HStack(spacing: 8) {
            Text(heatmapMode == .speed ? "0 km/h" : "回充")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            LinearGradient(
                colors: heatmapMode == .speed
                    ? [.blue, .cyan, .green, .yellow, .orange, .red]
                    : [.green, .cyan, .blue, .orange, .red],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 7)
            .clipShape(Capsule())

            Text(
                heatmapMode == .speed
                    ? String(format: "%.0f km/h", max(20.0, summary.maxSpeedKmh))
                    : String(format: "%.0f W", max(1200.0, summary.peakPowerWatts))
            )
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - 2. 一键导出 GPX / CSV / JSON

    private var exportActionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "导出数据（支持视频 HUD / 跨端备份）",
                systemImage: "square.and.arrow.up",
                tint: .indigo
            )

            Text("导出标准 GPX 1.1、CSV 或完整 JSON（支持导入到另一台 iOS / Android 设备）。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button {
                    exportTrip(format: .gpx)
                } label: {
                    Label("GPX", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    exportTrip(format: .csv)
                } label: {
                    Label("CSV", systemImage: "tablecells")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)

                Button {
                    exportTrip(format: .json)
                } label: {
                    Label("JSON", systemImage: "doc.text")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private enum ExportFormat { case gpx, csv, json }

    private func exportTrip(format: ExportFormat) {
        do {
            let url: URL
            switch format {
            case .gpx:
                url = try TripRecorderStore.shared.exportGPXFile(for: currentTrip)
            case .csv:
                url = try TripRecorderStore.shared.exportCSVFile(for: currentTrip)
            case .json:
                url = try TripArchiveTransfer.exportSingleTripFile(currentTrip)
            }
            shareItem = CustomShareableURL(url: url)
        } catch {
            exportErrorMessage = error.localizedDescription
        }
    }

    // MARK: - 3. 核心骑行统计

    private var coreRideStatsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: "行程概览",
                systemImage: "speedometer",
                trailingText: TripHistoryView.formatDateHeader(summary.startedAt),
                tint: .blue
            )

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                statCell(title: "校准总里程", value: String(format: "%.2f km", summary.distanceKm))
                statCell(title: "骑行时长", value: TripHistoryView.formatDuration(summary.durationSec))
                statCell(title: "平均车速", value: String(format: "%.1f km/h", summary.avgSpeedKmh))
                statCell(title: "最高极速", value: String(format: "%.1f km/h", summary.maxSpeedKmh))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 3.5 Schema v2 扩展维度

    private var extendedV2StatsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: "进阶维度分析",
                systemImage: "chart.bar.doc.horizontal.fill",
                trailingText: "v\(currentTrip.schemaVersion)",
                tint: .teal
            )

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                ForEach(Array(extendedV2Items.enumerated()), id: \.offset) { _, item in
                    statCell(title: item.title, value: item.value)
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 4. 能耗与电池极值统计

    private var energyAndBatteryStatsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: "能耗与电池极值",
                systemImage: "bolt.batteryblock.fill",
                tint: .orange
            )

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                statCell(
                    title: "平均能耗",
                    value: summary.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--"
                )
                statCell(
                    title: "消耗 / 回收电量",
                    value: String(format: "%.1f / %.1f Wh", summary.consumedWh, summary.regenWh)
                )
                statCell(
                    title: "峰值输出功率",
                    value: "\(Int(summary.peakPowerWatts.rounded())) W"
                )
                statCell(
                    title: "峰值回充功率",
                    value: "\(Int(summary.peakRegenWatts.rounded())) W"
                )
                statCell(
                    title: "最高电芯压差",
                    value: summary.maxCellDeltaMv.map { "\($0) mV" } ?? "--"
                )
                statCell(
                    title: "最高电芯 / MOS 温",
                    value: formatTempPair(cell: summary.maxCellTempC, mos: summary.maxMosTempC)
                )
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 5. 行程备注编辑

    private var noteEditorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "行程备注",
                systemImage: "note.text",
                trailingText: noteSavedFeedback ? "已保存" : nil,
                tint: .purple
            )

            TextField("记录路况、载重、胎压或改装测试心得…", text: $noteDraft, axis: .vertical)
                .lineLimit(2...5)
                .font(.subheadline)
                .padding(10)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack {
                if let updated = summary.updatedAt {
                    Text("更新于 \(TripHistoryView.formatDateHeader(updated))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    saveNote()
                } label: {
                    if isSavingNote {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("保存备注", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSavingNote || noteDraft.trimmingCharacters(in: .whitespacesAndNewlines) == (summary.note ?? ""))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func saveNote() {
        isSavingNote = true
        noteSavedFeedback = false
        customStore.updateRecordedTripNote(id: currentTrip.id, note: noteDraft) { updated in
            isSavingNote = false
            if let updated {
                currentTrip = updated
                noteDraft = updated.summary.note ?? ""
                noteSavedFeedback = true
            }
        }
    }

    private func statCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func formatTempPair(cell: Double?, mos: Double?) -> String {
        let c = cell.map { String(format: "%.0f℃", $0) } ?? "--"
        let m = mos.map { String(format: "%.0f℃", $0) } ?? "--"
        return "\(c) / \(m)"
    }
}

// MARK: - MapKit 分段热力着色渲染器

private struct TripHeatmapMapView: UIViewRepresentable {
    let points: [TripTrackPoint]
    let mode: TripHeatmapMode
    let maxSpeedKmh: Double
    let peakPowerWatts: Double

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: .zero)
        mapView.delegate = context.coordinator
        mapView.showsCompass = true
        mapView.showsScale = true
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let needsRefit = context.coordinator.lastPointCount != points.count
        context.coordinator.lastPointCount = points.count

        mapView.removeOverlays(mapView.overlays)
        mapView.removeAnnotations(mapView.annotations)

        guard points.count >= 2 else { return }

        let overlay = TripHeatmapOverlay(
            points: points,
            mode: mode,
            maxSpeedKmh: maxSpeedKmh,
            peakPowerWatts: peakPowerWatts
        )
        mapView.addOverlay(overlay, level: .aboveRoads)

        if let first = points.first {
            let startPin = TripEndpointAnnotation(
                coordinate: CLLocationCoordinate2D(latitude: first.latitude, longitude: first.longitude),
                title: "起点",
                isStart: true
            )
            mapView.addAnnotation(startPin)
        }
        if let last = points.last {
            let endPin = TripEndpointAnnotation(
                coordinate: CLLocationCoordinate2D(latitude: last.latitude, longitude: last.longitude),
                title: "终点",
                isStart: false
            )
            mapView.addAnnotation(endPin)
        }

        if needsRefit {
            let rect = overlay.boundingMapRect
            if !rect.isNull && !rect.isEmpty {
                let padded = mapView.mapRectThatFits(
                    rect,
                    edgePadding: UIEdgeInsets(top: 32, left: 32, bottom: 32, right: 32)
                )
                mapView.setVisibleMapRect(padded, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var lastPointCount: Int = 0

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let heatmap = overlay as? TripHeatmapOverlay {
                return TripHeatmapOverlayRenderer(heatmapOverlay: heatmap)
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let pin = annotation as? TripEndpointAnnotation else { return nil }
            let reuseId = pin.isStart ? "trip_start_pin" : "trip_end_pin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId) as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: pin, reuseIdentifier: reuseId)
            view.annotation = pin
            view.markerTintColor = pin.isStart ? .systemGreen : .systemRed
            view.glyphImage = UIImage(systemName: pin.isStart ? "play.fill" : "flag.checkered")
            view.displayPriority = .required
            return view
        }
    }
}

private final class TripEndpointAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let isStart: Bool

    init(coordinate: CLLocationCoordinate2D, title: String, isStart: Bool) {
        self.coordinate = coordinate
        self.title = title
        self.isStart = isStart
    }
}

private final class TripHeatmapOverlay: NSObject, MKOverlay {
    let points: [TripTrackPoint]
    let mode: TripHeatmapMode
    let maxSpeedKmh: Double
    let peakPowerWatts: Double
    let mapPoints: [MKMapPoint]
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(points: [TripTrackPoint], mode: TripHeatmapMode, maxSpeedKmh: Double, peakPowerWatts: Double) {
        self.points = points
        self.mode = mode
        self.maxSpeedKmh = max(10.0, maxSpeedKmh)
        self.peakPowerWatts = max(500.0, peakPowerWatts)

        let mps = points.map {
            MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude))
        }
        self.mapPoints = mps

        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for mp in mps {
            minX = min(minX, mp.x)
            minY = min(minY, mp.y)
            maxX = max(maxX, mp.x)
            maxY = max(maxY, mp.y)
        }
        let width = max(400.0, maxX - minX)
        let height = max(400.0, maxY - minY)
        self.boundingMapRect = MKMapRect(x: minX, y: minY, width: width, height: height)
        self.coordinate = MKMapPoint(x: (minX + maxX) / 2.0, y: (minY + maxY) / 2.0).coordinate
    }
}

private final class TripHeatmapOverlayRenderer: MKOverlayRenderer {
    private let heatmapOverlay: TripHeatmapOverlay

    init(heatmapOverlay: TripHeatmapOverlay) {
        self.heatmapOverlay = heatmapOverlay
        super.init(overlay: heatmapOverlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let mps = heatmapOverlay.mapPoints
        let pts = heatmapOverlay.points
        guard mps.count >= 2 else { return }

        let baseLineWidth = max(4.5, 6.0 / max(zoomScale, 0.0001))
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)

        // Subtle dark casing underneath for daylight/dark map contrast
        context.setLineWidth(baseLineWidth * 1.45)
        context.setStrokeColor(UIColor.black.withAlphaComponent(0.35).cgColor)
        context.beginPath()
        for (idx, mp) in mps.enumerated() {
            let p = point(for: mp)
            if idx == 0 { context.move(to: p) } else { context.addLine(to: p) }
        }
        context.strokePath()

        // Per-segment thermal color pass
        context.setLineWidth(baseLineWidth)
        for i in 0..<(mps.count - 1) {
            let p0 = point(for: mps[i])
            let p1 = point(for: mps[i + 1])
            let color = segmentColor(for: pts[i], next: pts[i + 1])
            context.setStrokeColor(color.cgColor)
            context.beginPath()
            context.move(to: p0)
            context.addLine(to: p1)
            context.strokePath()
        }

        context.restoreGState()
    }

    private func segmentColor(for a: TripTrackPoint, next b: TripTrackPoint) -> UIColor {
        switch heatmapOverlay.mode {
        case .speed:
            let avgSpeed = (a.speedKmh + b.speedKmh) * 0.5
            let t = min(1.0, max(0.0, avgSpeed / heatmapOverlay.maxSpeedKmh))
            return speedThermalColor(t: t)
        case .power:
            let pA = a.powerWatts ?? 0.0
            let pB = b.powerWatts ?? pA
            let avgP = (pA + pB) * 0.5
            return powerThermalColor(watts: avgP, peakWatts: heatmapOverlay.peakPowerWatts)
        }
    }

    private func speedThermalColor(t: Double) -> UIColor {
        // 0.0 blue -> 0.35 cyan/green -> 0.70 amber -> 1.0 red
        let stops: [(Double, CGFloat, CGFloat, CGFloat)] = [
            (0.00, 0.15, 0.45, 0.98),
            (0.30, 0.08, 0.78, 0.88),
            (0.55, 0.16, 0.82, 0.38),
            (0.80, 0.98, 0.68, 0.10),
            (1.00, 0.95, 0.22, 0.22),
        ]
        return interpolateStops(t: t, stops: stops)
    }

    private func powerThermalColor(watts: Double, peakWatts: Double) -> UIColor {
        if watts < -50.0 {
            // Regen braking -> emerald green
            return UIColor(red: 0.12, green: 0.82, blue: 0.45, alpha: 1.0)
        }
        let t = min(1.0, max(0.0, watts / peakWatts))
        let stops: [(Double, CGFloat, CGFloat, CGFloat)] = [
            (0.00, 0.16, 0.72, 0.96),
            (0.45, 0.22, 0.46, 0.96),
            (0.75, 0.98, 0.58, 0.12),
            (1.00, 0.95, 0.18, 0.24),
        ]
        return interpolateStops(t: t, stops: stops)
    }

    private func interpolateStops(
        t: Double,
        stops: [(Double, CGFloat, CGFloat, CGFloat)]
    ) -> UIColor {
        guard let first = stops.first, let last = stops.last else { return .systemBlue }
        if t <= first.0 { return UIColor(red: first.1, green: first.2, blue: first.3, alpha: 1.0) }
        if t >= last.0 { return UIColor(red: last.1, green: last.2, blue: last.3, alpha: 1.0) }
        for i in 0..<(stops.count - 1) {
            let s0 = stops[i]
            let s1 = stops[i + 1]
            if t >= s0.0 && t <= s1.0 {
                let frac = CGFloat((t - s0.0) / max(1e-6, s1.0 - s0.0))
                let r = s0.1 + (s1.1 - s0.1) * frac
                let g = s0.2 + (s1.2 - s0.2) * frac
                let b = s0.3 + (s1.3 - s0.3) * frac
                return UIColor(red: r, green: g, blue: b, alpha: 1.0)
            }
        }
        return .systemBlue
    }
}
#endif
