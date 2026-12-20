// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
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

    @State private var maskStartEndRegion = true
    @State private var hideExactTimestamp = false
    @State private var hideDeviceAndNote = false
    @State private var shareURL: CustomShareableURL?
    @State private var renderError: String?

    private var maskedTrackCoords: [(Double, Double)] {
        RideSharePrivacyHelper.maskedCoordinates(
            from: trip.trackPoints,
            maskStartEndRegion: maskStartEndRegion,
            maskRadiusMeters: 300.0
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    posterCanvas
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("隐私脱敏选项")
                            .font(.subheadline.weight(.semibold))
                        Toggle("隐藏起终点 300m 敏感区域", isOn: $maskStartEndRegion)
                        Toggle("隐藏精确出发时间（仅保留日期）", isOn: $hideExactTimestamp)
                        Toggle("隐藏车辆配置与备注信息", isOn: $hideDeviceAndNote)
                    }
                    .font(.subheadline)
                    .padding(14)
                    .customNativeCard()

                    Button {
                        exportPosterPNG()
                    } label: {
                        Label("生成高清海报并分享", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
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
                CustomActivityShareSheet(items: [item.url])
            }
            .alert("生成失败", isPresented: Binding(get: { renderError != nil }, set: { if !$0 { renderError = nil } })) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(renderError ?? "")
            }
        }
    }

    private var posterCanvas: some View {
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
                if maskStartEndRegion {
                    Text("起终点已脱敏")
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(.white.opacity(0.8))
                }
            }

            // Vector route silhouette (never falls back to unmasked short route when privacy mask is enabled)
            ZStack {
                if maskedTrackCoords.count >= 2 {
                    PosterRouteCanvas(coords: maskedTrackCoords)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: maskStartEndRegion ? "eye.slash.fill" : "location.slash")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.6))
                        Text(maskStartEndRegion ? "短途轨迹已完全隐藏（起终点 300m 脱敏保护）" : "无有效 GPS 轨迹")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 180)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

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
                posterMetric("最高极速", String(format: "%.1f km/h", s.maxSpeedKmh))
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
    private func exportPosterPNG() {
        let renderer = ImageRenderer(content: posterCanvas)
        renderer.scale = 3.0
        guard let img = renderer.uiImage, let png = img.pngData() else {
            renderError = "无法渲染海报图像。"
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ride_poster_\(trip.id).png")
        do {
            try png.write(to: url, options: .atomic)
            shareURL = CustomShareableURL(url: url)
        } catch {
            renderError = error.localizedDescription
        }
    }
}

private struct PosterRouteCanvas: View {
    let coords: [(Double, Double)]

    var body: some View {
        Canvas { ctx, size in
            guard coords.count >= 2 else { return }
            let lats = coords.map(\.0), lons = coords.map(\.1)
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
            for (idx, c) in coords.enumerated() {
                let x = offsetX + CGFloat(c.1 - minLon) * scale
                let y = offsetY + CGFloat(maxLat - c.0) * scale
                if idx == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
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
