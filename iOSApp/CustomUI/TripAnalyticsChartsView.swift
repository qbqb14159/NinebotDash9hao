// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

// MARK: - Phase 2: Interactive Dual-Axis Multi-Metric Telemetry Chart

enum RideChartXAxisMode: String, CaseIterable, Identifiable {
    case time
    case distance
    var id: String { rawValue }
    var title: String { self == .time ? "时间轴" : "里程轴" }
}

private extension RideChartMetricKind {
    var color: Color {
        switch self {
        case .speed: return .blue
        case .acceleration: return .mint
        case .power: return .orange
        case .current: return .pink
        case .voltage: return .purple
        case .soc: return .green
        case .cellDelta: return .red
        case .altitude: return .teal
        case .grade: return .brown
        case .gear: return .indigo
        case .cumulativeWh: return .yellow
        }
    }
}

struct TripAnalyticsChartsView: View {
    let points: [TripTrackPoint]
    @Binding var selectedTimestamp: TimeInterval?
    @Binding var highlightRange: ClosedRange<TimeInterval>?

    @State private var xAxisMode: RideChartXAxisMode = .time
    @State private var primaryMetric: RideChartMetricKind = .speed
    @State private var secondaryMetric: RideChartMetricKind? = .power
    @State private var zoomLevel: Double = 1.0
    @State private var panOffset: Double = 0.0

    private var rows: [RideChartSampleRow] {
        Self.buildRows(from: points)
    }

    private var availableMetrics: [RideChartMetricKind] {
        RideChartMetricKind.allCases.filter { kind in
            rows.contains { $0.values[kind] != nil }
        }
    }

    private var visibleWindow: ClosedRange<Double> {
        guard let last = rows.last else { return 0...1 }
        let totalMax = max(1e-6, xAxisMode == .time ? last.elapsedSec : last.distanceKm)
        if let hr = highlightRange, let firstTs = rows.first?.timestamp {
            if xAxisMode == .time {
                let lo = max(0, hr.lowerBound - firstTs)
                let hi = min(totalMax, max(lo + 1.0, hr.upperBound - firstTs))
                return lo...hi
            } else {
                let loRow = rows.first { $0.timestamp >= hr.lowerBound } ?? rows.first!
                let hiRow = rows.last { $0.timestamp <= hr.upperBound } ?? last
                return loRow.distanceKm...max(loRow.distanceKm + 0.05, hiRow.distanceKm)
            }
        }
        let span = totalMax / max(1.0, zoomLevel)
        let lo = min(max(0.0, panOffset * (totalMax - span)), max(0.0, totalMax - span))
        return lo...(lo + span)
    }

    private var visibleRows: [RideChartSampleRow] {
        let win = visibleWindow
        return rows.filter { row in
            let x = xAxisMode == .time ? row.elapsedSec : row.distanceKm
            return x >= win.lowerBound - 1e-6 && x <= win.upperBound + 1e-6
        }
    }

    private var selectedRow: RideChartSampleRow? {
        guard let ts = selectedTimestamp else { return nil }
        return rows.min { abs($0.timestamp - ts) < abs($1.timestamp - ts) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("横轴", selection: $xAxisMode) {
                    ForEach(RideChartXAxisMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 160)

                Spacer()

                HStack(spacing: 4) {
                    Button {
                        highlightRange = nil
                        zoomLevel = max(1.0, zoomLevel / 2.0)
                        if zoomLevel <= 1.01 { panOffset = 0 }
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(zoomLevel <= 1.01 && highlightRange == nil)

                    Text(highlightRange != nil ? "分段" : "\(Int(zoomLevel))x")
                        .font(.caption2.monospacedDigit())
                        .frame(minWidth: 28)

                    Button {
                        highlightRange = nil
                        zoomLevel = min(8.0, zoomLevel * 2.0)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(zoomLevel >= 8.0)
                }
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(availableMetrics) { m in
                        Button("\(m.title) (\(m.unit))") { primaryMetric = m }
                    }
                } label: {
                    metricChip(title: "主曲线", metric: primaryMetric)
                }

                Menu {
                    Button("关闭副曲线") { secondaryMetric = nil }
                    Divider()
                    ForEach(availableMetrics) { m in
                        Button("\(m.title) (\(m.unit))") { secondaryMetric = m }
                    }
                } label: {
                    if let sec = secondaryMetric {
                        metricChip(title: "副曲线", metric: sec)
                    } else {
                        Text("副曲线：关")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                    }
                }

                Spacer()

                if selectedTimestamp != nil || highlightRange != nil {
                    Button("重置") {
                        selectedTimestamp = nil
                        highlightRange = nil
                        zoomLevel = 1.0
                        panOffset = 0.0
                    }
                    .font(.caption2.weight(.semibold))
                }
            }

            if visibleRows.count >= 2 {
                chartCanvas
                    .frame(height: 190)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if zoomLevel > 1.01 && highlightRange == nil {
                    Slider(value: $panOffset, in: 0...1)
                        .tint(.blue)
                }

                rangeStatsStrip
            } else {
                Text("当前区间数据点不足，无法绘制曲线。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            }
        }
        .onAppear {
            if !availableMetrics.contains(primaryMetric), let first = availableMetrics.first {
                primaryMetric = first
            }
            if let sec = secondaryMetric, !availableMetrics.contains(sec) {
                secondaryMetric = availableMetrics.first { $0 != primaryMetric }
            }
        }
    }

    private func metricChip(title: String, metric: RideChartMetricKind) -> some View {
        HStack(spacing: 4) {
            Circle().fill(metric.color).frame(width: 7, height: 7)
            Text("\(title)：\(metric.title) (\(metric.unit))")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(metric.color.opacity(0.14), in: Capsule())
        .foregroundStyle(metric.color)
    }

    private var chartCanvas: some View {
        let win = visibleWindow
        // V3-06: Downsample primary and secondary metrics independently while strictly preserving gap breaks.
        let primaryDrawRows = Self.downsamplePreservingExtrema(visibleRows, metric: primaryMetric, maxPoints: 260)
        let secondaryDrawRows = secondaryMetric.map { Self.downsamplePreservingExtrema(visibleRows, metric: $0, maxPoints: 260) } ?? []
        let primaryBounds = Self.bounds(for: visibleRows, metric: primaryMetric)
        let secBounds = secondaryMetric.map { Self.bounds(for: visibleRows, metric: $0) }

        return GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let pad = EdgeInsets(top: 14, leading: 36, bottom: 20, trailing: secondaryMetric == nil ? 12 : 38)
                    let plotW = max(10, size.width - pad.leading - pad.trailing)
                    let plotH = max(10, size.height - pad.top - pad.bottom)
                    let xSpan = max(1e-6, win.upperBound - win.lowerBound)

                    func xPos(_ row: RideChartSampleRow) -> CGFloat {
                        let xv = xAxisMode == .time ? row.elapsedSec : row.distanceKm
                        return pad.leading + CGFloat((xv - win.lowerBound) / xSpan) * plotW
                    }
                    func yPos(_ val: Double, bounds: (Double, Double)) -> CGFloat {
                        let span = max(1e-6, bounds.1 - bounds.0)
                        let norm = min(1.0, max(0.0, (val - bounds.0) / span))
                        return pad.top + (1.0 - CGFloat(norm)) * plotH
                    }

                    // Grid lines
                    for i in 0...3 {
                        let y = pad.top + plotH * CGFloat(i) / 3.0
                        var grid = Path()
                        grid.move(to: CGPoint(x: pad.leading, y: y))
                        grid.addLine(to: CGPoint(x: pad.leading + plotW, y: y))
                        ctx.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 0.5)
                    }

                    // Secondary curve (independently downsampled for secondary extrema + gap breaks)
                    if let sec = secondaryMetric, let sb = secBounds {
                        var path = Path()
                        var open = false
                        for row in secondaryDrawRows {
                            if row.isGapBreakBefore { open = false }
                            guard let val = row.values[sec] else { open = false; continue }
                            let pt = CGPoint(x: xPos(row), y: yPos(val, bounds: sb))
                            if !open { path.move(to: pt); open = true } else { path.addLine(to: pt) }
                        }
                        ctx.stroke(path, with: .color(sec.color.opacity(0.75)), lineWidth: 1.5)
                    }

                    // Primary curve (breaks on gaps)
                    var pPath = Path()
                    var pOpen = false
                    for row in primaryDrawRows {
                        if row.isGapBreakBefore { pOpen = false }
                        guard let val = row.values[primaryMetric] else { pOpen = false; continue }
                        let pt = CGPoint(x: xPos(row), y: yPos(val, bounds: primaryBounds))
                        if !pOpen { pPath.move(to: pt); pOpen = true } else { pPath.addLine(to: pt) }
                    }
                    ctx.stroke(pPath, with: .color(primaryMetric.color), lineWidth: 2.0)

                    // Cursor line
                    if let sel = selectedRow {
                        let cx = xPos(sel)
                        if cx >= pad.leading && cx <= pad.leading + plotW {
                            var cursor = Path()
                            cursor.move(to: CGPoint(x: cx, y: pad.top))
                            cursor.addLine(to: CGPoint(x: cx, y: pad.top + plotH))
                            ctx.stroke(cursor, with: .color(.primary.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            if let val = sel.values[primaryMetric] {
                                let cy = yPos(val, bounds: primaryBounds)
                                ctx.fill(Path(ellipseIn: CGRect(x: cx - 4, y: cy - 4, width: 8, height: 8)), with: .color(primaryMetric.color))
                            }
                        }
                    }
                }

                // Y-axis labels
                VStack {
                    HStack {
                        Text(Self.shortNum(primaryBounds.1)).foregroundStyle(primaryMetric.color)
                        Spacer()
                        if let sec = secondaryMetric, let sb = secBounds {
                            Text(Self.shortNum(sb.1)).foregroundStyle(sec.color)
                        }
                    }
                    Spacer()
                    HStack {
                        Text(Self.shortNum(primaryBounds.0)).foregroundStyle(primaryMetric.color)
                        Spacer()
                        if let sec = secondaryMetric, let sb = secBounds {
                            Text(Self.shortNum(sb.0)).foregroundStyle(sec.color)
                        }
                    }
                }
                .font(.system(size: 9).monospacedDigit())
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let padL: CGFloat = 36
                        let padR: CGFloat = secondaryMetric == nil ? 12 : 38
                        let plotW = max(10, geo.size.width - padL - padR)
                        let frac = min(1.0, max(0.0, Double((value.location.x - padL) / plotW)))
                        let targetX = win.lowerBound + frac * (win.upperBound - win.lowerBound)
                        if let nearest = visibleRows.min(by: {
                            let xa = xAxisMode == .time ? $0.elapsedSec : $0.distanceKm
                            let xb = xAxisMode == .time ? $1.elapsedSec : $1.distanceKm
                            return abs(xa - targetX) < abs(xb - targetX)
                        }) {
                            selectedTimestamp = nearest.timestamp
                        }
                    }
            )
        }
    }

    private var rangeStatsStrip: some View {
        let vals = visibleRows.compactMap { $0.values[primaryMetric] }
        let avg = vals.isEmpty ? nil : (vals.reduce(0, +) / Double(vals.count))
        let maxV = vals.max()
        let minV = vals.min()

        return VStack(alignment: .leading, spacing: 4) {
            if let sel = selectedRow {
                HStack(spacing: 10) {
                    Text(xAxisMode == .time
                         ? "游标 \(TripHistoryView.formatDuration(sel.elapsedSec))"
                         : String(format: "游标 %.2f km", sel.distanceKm))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                    if let v1 = sel.values[primaryMetric] {
                        Text("\(primaryMetric.title) \(Self.shortNum(v1)) \(primaryMetric.unit)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(primaryMetric.color)
                    }
                    if let sec = secondaryMetric, let v2 = sel.values[sec] {
                        Text("\(sec.title) \(Self.shortNum(v2)) \(sec.unit)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(sec.color)
                    }
                    Spacer()
                }
            }
            HStack(spacing: 12) {
                Text("区间统计（原始数据）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let avg { Text("均 \(Self.shortNum(avg))").font(.caption2.monospacedDigit()) }
                if let maxV { Text("峰 \(Self.shortNum(maxV))").font(.caption2.monospacedDigit()) }
                if let minV { Text("谷 \(Self.shortNum(minV))").font(.caption2.monospacedDigit()) }
                Spacer()
            }
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Raw Data Extraction & Peak-Preserving Downsampling (delegated to Core RideChartDownsampler)

    static func buildRows(from raw: [TripTrackPoint]) -> [RideChartSampleRow] {
        RideChartDownsampler.buildRows(from: raw)
    }

    static func downsamplePreservingExtrema(
        _ rows: [RideChartSampleRow], metric: RideChartMetricKind, maxPoints: Int
    ) -> [RideChartSampleRow] {
        RideChartDownsampler.downsamplePreservingExtrema(rows, metric: metric, maxPoints: maxPoints)
    }

    private static func bounds(for rows: [RideChartSampleRow], metric: RideChartMetricKind) -> (Double, Double) {
        let vals = rows.compactMap { $0.values[metric] }
        guard let lo = vals.min(), let hi = vals.max() else { return (0, 1) }
        if abs(hi - lo) < 1e-6 { return (lo - 1, hi + 1) }
        let pad = (hi - lo) * 0.08
        return (lo - pad, hi + pad)
    }

    private static func shortNum(_ v: Double) -> String {
        if abs(v) >= 100 { return String(format: "%.0f", v) }
        return String(format: "%.1f", v)
    }
}
#endif
