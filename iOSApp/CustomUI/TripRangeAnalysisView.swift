// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// UI 3：单次行程自定义区间分析（折叠/展开卡片）
/// - 拖动起止双滑块时严格走 `TripRangePrefixIndex.quickPreview(...)`（O(log N) 毫秒级轻量预览）
/// - 松手或点击确认后再异步执行完整 `TripRangeSelectionEngine.analyze(...)`
/// - 与 `TripDetailView` 的热力地图高亮区间 (`highlightRange`)、遥测曲线游标 (`selectedTimestamp`) 与手动标记双向联动
struct TripRangeAnalysisView: View {
    let trip: RecordedTrip
    let manualMarkers: [TripManualMarker]
    @Binding var selectedTimestamp: TimeInterval?
    @Binding var highlightRange: ClosedRange<TimeInterval>?
    @Binding var isExpanded: Bool

    @State private var prefixIndex: TripRangePrefixIndex?
    @State private var startFrac: Double = 0.0
    @State private var endFrac: Double = 1.0
    @State private var isDraggingSlider: Bool = false
    @State private var quickPreview: TripRangeQuickPreview?
    @State private var fullReport: TripRangeAnalysisReport?
    @State private var isComputingFull: Bool = false
    @State private var analysisTask: Task<Void, Never>?

    private var minTs: TimeInterval {
        prefixIndex?.minTimestamp ?? trip.trackPoints.first?.timestamp ?? trip.summary.startedAt
    }

    private var maxTs: TimeInterval {
        prefixIndex?.maxTimestamp ?? trip.trackPoints.last?.timestamp ?? trip.summary.endedAt
    }

    private var totalSpanSec: TimeInterval {
        max(1.0, maxTs - minTs)
    }

    private var currentStartTs: TimeInterval {
        minTs + min(startFrac, endFrac) * totalSpanSec
    }

    private var currentEndTs: TimeInterval {
        minTs + max(startFrac, endFrac) * totalSpanSec
    }

    private var isFullTripSelected: Bool {
        startFrac <= 0.002 && endFrac >= 0.998
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack {
                    CustomCardHeader(
                        title: "自定义区间分析",
                        systemImage: "selection.pin.in.out",
                        trailingText: headerTrailingText,
                        tint: .indigo
                    )
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                if trip.trackPoints.count < 2 {
                    Text("本趟轨迹点不足 2 个，无法进行区间分析。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    rangeSliderSection
                    quickAdjustControlsBar

                    if isDraggingSlider, let preview = quickPreview {
                        quickPreviewMetricsCard(preview)
                    } else if let report = fullReport {
                        fullReportMetricsSection(report)
                    } else if isComputingFull {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在计算区间完整指标…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    }
                }
            }
        }
        .padding(14)
        .customNativeCard()
        .task(id: "\(trip.id)-\(trip.trackPoints.count)") {
            await buildIndexAndInitialAnalyze()
        }
        .onChange(of: highlightRange) { newRange in
            syncFromExternalHighlightRange(newRange)
        }
        .onChange(of: manualMarkers.count) { _ in
            if !isDraggingSlider && isExpanded {
                triggerFullAnalysis()
            }
        }
        .onDisappear {
            analysisTask?.cancel()
        }
    }

    private var headerTrailingText: String {
        if isFullTripSelected {
            return "全程"
        }
        let sOff = max(0, currentStartTs - minTs)
        let eOff = max(sOff, currentEndTs - minTs)
        return "\(TripHistoryView.formatDuration(sOff)) – \(TripHistoryView.formatDuration(eOff))"
    }

    // MARK: - 1. Interactive Dual-Handle Timeline Slider

    private var rangeSliderSection: some View {
        let startOffset = max(0, currentStartTs - minTs)
        let endOffset = max(startOffset, currentEndTs - minTs)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("A \(TripHistoryView.formatDuration(startOffset))", systemImage: "a.circle.fill")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.blue)
                Spacer()
                Text("跨度 \(TripHistoryView.formatDuration(max(0, endOffset - startOffset)))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Label("B \(TripHistoryView.formatDuration(endOffset))", systemImage: "b.circle.fill")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.purple)
            }

            TripDualRangeSlider(
                lowerValue: $startFrac,
                upperValue: $endFrac,
                markerFractions: manualMarkerFractions,
                onScrubChanged: { dragging in
                    isDraggingSlider = dragging
                    updateQuickPreviewAndMapHighlight()
                    if !dragging {
                        triggerFullAnalysis()
                    }
                }
            )
            .frame(height: 36)
        }
    }

    private var manualMarkerFractions: [Double] {
        guard totalSpanSec > 0 else { return [] }
        return manualMarkers.compactMap { m in
            let f = (m.createdAt - minTs) / totalSpanSec
            guard f.isFinite else { return nil }
            return min(1.0, max(0.0, f))
        }
    }

    // MARK: - 2. Fine-Tune, Cursor Link, Swap & Reset Bar

    private var quickAdjustControlsBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button("A -10s") { nudgeBound(isStart: true, deltaSec: -10) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("A +10s") { nudgeBound(isStart: true, deltaSec: 10) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Spacer()
                Button("B -10s") { nudgeBound(isStart: false, deltaSec: -10) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("B +10s") { nudgeBound(isStart: false, deltaSec: 10) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
            .font(.caption2.monospacedDigit())

            HStack(spacing: 6) {
                if let cursorTs = selectedTimestamp {
                    Button {
                        applyBoundTimestamp(cursorTs, isStart: true)
                    } label: {
                        Label("游标→A", systemImage: "arrow.down.to.line")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button {
                        applyBoundTimestamp(cursorTs, isStart: false)
                    } label: {
                        Label("游标→B", systemImage: "arrow.down.to.line")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Button {
                    swap(&startFrac, &endFrac)
                    if startFrac > endFrac { swap(&startFrac, &endFrac) }
                    selectedTimestamp = currentStartTs
                    updateQuickPreviewAndMapHighlight()
                    triggerFullAnalysis()
                } label: {
                    Label("定位起点", systemImage: "scope")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Spacer()

                Button {
                    resetToFullTrip()
                } label: {
                    Label("恢复全程分析", systemImage: "arrow.counterclockwise")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.mini)
                .disabled(isFullTripSelected && highlightRange == nil)
            }
        }
    }

    // MARK: - 3. 60fps Lightweight Preview Card (While Dragging)

    private func quickPreviewMetricsCard(_ p: TripRangeQuickPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("拖动实时预览（松手后计算完整指标）")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.indigo)
                Spacer()
                Text("\(p.pointCount) 点")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                metricCell("区间里程", String(format: "%.2f km", p.distanceKm))
                metricCell("区间历时", TripHistoryView.formatDuration(p.elapsedDurationSec))
                metricCell("平均车速", String(format: "%.1f km/h", p.avgSpeedKmh))
                metricCell("区间能耗", p.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--")
                metricCell("净耗电 / 回充", String(format: "%.0f / %.0f Wh", p.netWh, p.regenWh))
                metricCell("断连 / 跨段", "\(p.gapCount) 处 · \(p.crossesSegmentBoundary ? "跨分段" : "连续")")
            }
        }
        .padding(10)
        .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 4. Full Exact Analysis Report

    private func fullReportMetricsSection(_ r: TripRangeAnalysisReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Core speed, distance, time
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                metricCell("区间距离", String(format: "%.2f km", r.distanceKm))
                metricCell("总历时", TripHistoryView.formatDuration(r.elapsedDurationSec))
                metricCell("骑行 / 停车时长", "\(TripHistoryView.formatDuration(r.movingDurationSec)) / \(TripHistoryView.formatDuration(r.totalStopDurationSec))")
                metricCell("均速 / 极速", String(format: "%.1f / %.1f km/h", r.avgSpeedKmh, r.maxSpeedKmh))

                // Elevation & grade
                metricCell(
                    "爬升 / 下降",
                    "\(r.elevationGainMeters.map { String(format: "+%.0fm", $0) } ?? "—") / \(r.elevationLossMeters.map { String(format: "-%.0fm", $0) } ?? "—")"
                )
                metricCell(
                    "有效坡度",
                    r.effectiveGradePercent.map { String(format: "%@%.1f%%", $0 >= 0 ? "+" : "", $0) } ?? "—"
                )

                // Power & energy
                metricCell(
                    "均功率 / 峰值输出",
                    "\(r.avgPowerWatts.map { "\(Int($0.rounded()))W" } ?? "--") / \(Int(r.peakDischargePowerWatts.rounded()))W"
                )
                metricCell(
                    "峰值回充 / 回收电量",
                    "\(Int(r.peakRegenPowerWatts.rounded()))W · \(String(format: "%.0f Wh", r.regenWh))"
                )
                metricCell(
                    "放电 / 净能耗",
                    String(format: "%.0f / %.0f Wh", r.consumedWh, r.netWh)
                )
                metricCell(
                    "区间平均能耗",
                    r.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--"
                )

                // Battery & electrical
                metricCell(
                    "起止 SOC",
                    formatSocSpan(start: r.startSocPercent, end: r.endSocPercent, delta: r.socDeltaPercent)
                )
                metricCell(
                    "起止电压 / 最大压降",
                    formatVoltageSpan(start: r.startVoltageV, end: r.endVoltageV, maxDrop: r.maxVoltageDropV)
                )
                metricCell(
                    "放电均流 / 峰流",
                    "\(r.avgDischargeCurrentA.map { String(format: "%.1fA", $0) } ?? "--") / \(r.peakDischargeCurrentA.map { String(format: "%.1fA", $0) } ?? "--")"
                )
                metricCell(
                    "电池温度变化",
                    formatBatteryTemp(start: r.startBatteryTempC, end: r.endBatteryTempC, delta: r.batteryTempDeltaC)
                )
            }

            // Data quality summary strip
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.caption2)
                        .foregroundStyle(r.dataQuality.grade == .a ? .green : (r.dataQuality.grade == .b ? .blue : .orange))
                    Text("区间数据质量 \(r.dataQuality.grade.label) · \(r.dataQuality.pointCount) 点 · GPS \(Int((r.dataQuality.validGpsRatio * 100).rounded()))% · 断连 \(r.dataQuality.gapCount) 处")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                }
                if r.dataQuality.crossesSegmentBoundary {
                    Text("• 选区跨越 \(r.dataQuality.segmentCount) 个合并分段，段间暂停不计入里程与能耗。")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                ForEach(r.dataQuality.notes.prefix(3), id: \.self) { note in
                    Text("• \(note)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            // In-range events (auto + manual)
            if !r.timelineEvents.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("区间内事件（自动 \(max(0, r.timelineEvents.count - r.manualMarkers.count)) · 手动 \(r.manualMarkers.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(r.timelineEvents.prefix(8))) { ev in
                        Button {
                            selectedTimestamp = ev.timestamp
                        } label: {
                            HStack(spacing: 8) {
                                Text(TripHistoryView.formatDuration(ev.elapsedSec))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 42, alignment: .leading)
                                Text(ev.title)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ev.category == .manualMarker ? .pink : .primary)
                                Spacer()
                                Text(ev.detail)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Actions & Sync

    private func buildIndexAndInitialAnalyze() async {
        let t = trip
        let idx = await Task.detached(priority: .userInitiated) {
            TripRangeSelectionEngine.buildPrefixIndex(for: t)
        }.value
        guard !Task.isCancelled else { return }
        self.prefixIndex = idx
        if let hr = highlightRange {
            syncFromExternalHighlightRange(hr)
        } else {
            self.startFrac = 0.0
            self.endFrac = 1.0
            triggerFullAnalysis()
        }
    }

    private func syncFromExternalHighlightRange(_ range: ClosedRange<TimeInterval>?) {
        guard totalSpanSec > 0 else { return }
        guard let range else {
            if !isFullTripSelected {
                startFrac = 0.0
                endFrac = 1.0
                triggerFullAnalysis()
            }
            return
        }
        let newStart = min(1.0, max(0.0, (range.lowerBound - minTs) / totalSpanSec))
        let newEnd = min(1.0, max(newStart, (range.upperBound - minTs) / totalSpanSec))
        if abs(newStart - startFrac) > 0.002 || abs(newEnd - endFrac) > 0.002 {
            startFrac = newStart
            endFrac = newEnd
            if let idx = prefixIndex {
                quickPreview = idx.quickPreview(startTimestamp: range.lowerBound, endTimestamp: range.upperBound)
            }
            triggerFullAnalysis()
        }
    }

    private func nudgeBound(isStart: Bool, deltaSec: TimeInterval) {
        let deltaFrac = deltaSec / totalSpanSec
        if isStart {
            startFrac = min(endFrac - 0.005, max(0.0, startFrac + deltaFrac))
        } else {
            endFrac = max(startFrac + 0.005, min(1.0, endFrac + deltaFrac))
        }
        selectedTimestamp = isStart ? currentStartTs : currentEndTs
        updateQuickPreviewAndMapHighlight()
        triggerFullAnalysis()
    }

    private func applyBoundTimestamp(_ ts: TimeInterval, isStart: Bool) {
        let frac = min(1.0, max(0.0, (ts - minTs) / totalSpanSec))
        if isStart {
            if frac > endFrac {
                startFrac = endFrac
                endFrac = frac
            } else {
                startFrac = frac
            }
        } else {
            if frac < startFrac {
                endFrac = startFrac
                startFrac = frac
            } else {
                endFrac = frac
            }
        }
        updateQuickPreviewAndMapHighlight()
        triggerFullAnalysis()
    }

    private func resetToFullTrip() {
        startFrac = 0.0
        endFrac = 1.0
        highlightRange = nil
        quickPreview = nil
        triggerFullAnalysis()
    }

    private func updateQuickPreviewAndMapHighlight() {
        let s = currentStartTs
        let e = currentEndTs
        if isFullTripSelected {
            highlightRange = nil
        } else if e > s {
            highlightRange = s...e
        }
        if let idx = prefixIndex {
            quickPreview = idx.quickPreview(startTimestamp: s, endTimestamp: e)
        }
    }

    private func triggerFullAnalysis() {
        analysisTask?.cancel()
        let t = trip
        let s = currentStartTs
        let e = currentEndTs
        let markers = manualMarkers
        isComputingFull = true
        analysisTask = Task.detached(priority: .userInitiated) {
            let report = TripRangeSelectionEngine.analyze(
                trip: t,
                startTimestamp: s,
                endTimestamp: e,
                manualMarkers: markers
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.fullReport = report
                self.isComputingFull = false
            }
        }
    }

    // MARK: - Formatting Helpers

    private func metricCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func formatSocSpan(start: Int?, end: Int?, delta: Int?) -> String {
        guard let s = start, let e = end else { return "--" }
        if let d = delta {
            return "\(s)% → \(e)% (\(d >= 0 ? "-" : "+")\(abs(d))%)"
        }
        return "\(s)% → \(e)%"
    }

    private func formatVoltageSpan(start: Double?, end: Double?, maxDrop: Double?) -> String {
        let span: String = {
            if let s = start, let e = end {
                return String(format: "%.1f→%.1fV", s, e)
            }
            return "--"
        }()
        if let drop = maxDrop {
            return "\(span) · 降\(String(format: "%.1fV", drop))"
        }
        return span
    }

    private func formatBatteryTemp(start: Double?, end: Double?, delta: Double?) -> String {
        guard let s = start, let e = end else {
            return "无温度遥测"
        }
        let d = delta ?? (e - s)
        return String(format: "%.0f→%.0f℃ (%@%.1f℃)", s, e, d >= 0 ? "+" : "", d)
    }
}

// MARK: - Native Dual-Handle Range Slider

private struct TripDualRangeSlider: View {
    @Binding var lowerValue: Double
    @Binding var upperValue: Double
    let markerFractions: [Double]
    let onScrubChanged: (Bool) -> Void

    private let handleSize: CGFloat = 24
    private let minGap: Double = 0.01

    var body: some View {
        GeometryReader { geo in
            let usableW = max(1, geo.size.width - handleSize)
            let loX = CGFloat(min(1, max(0, lowerValue))) * usableW + handleSize / 2
            let hiX = CGFloat(min(1, max(0, upperValue))) * usableW + handleSize / 2
            let midY = geo.size.height / 2

            ZStack(alignment: .leading) {
                // Track background
                Capsule()
                    .fill(Color.secondary.opacity(0.20))
                    .frame(height: 6)
                    .padding(.horizontal, handleSize / 2)

                // Active selected track
                Capsule()
                    .fill(Color.indigo)
                    .frame(width: max(4, hiX - loX), height: 6)
                    .offset(x: loX)

                // Manual marker ticks on track
                ForEach(Array(markerFractions.enumerated()), id: \.offset) { _, frac in
                    let mx = CGFloat(frac) * usableW + handleSize / 2
                    Circle()
                        .fill(Color.pink)
                        .frame(width: 5, height: 5)
                        .position(x: mx, y: midY - 10)
                }

                // Start handle (A)
                Circle()
                    .fill(Color.blue)
                    .frame(width: handleSize, height: handleSize)
                    .overlay(
                        Text("A")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .position(x: loX, y: midY)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let raw = Double((value.location.x - handleSize / 2) / usableW)
                                lowerValue = min(upperValue - minGap, max(0.0, raw))
                                onScrubChanged(true)
                            }
                            .onEnded { _ in
                                onScrubChanged(false)
                            }
                    )

                // End handle (B)
                Circle()
                    .fill(Color.purple)
                    .frame(width: handleSize, height: handleSize)
                    .overlay(
                        Text("B")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .position(x: hiX, y: midY)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let raw = Double((value.location.x - handleSize / 2) / usableW)
                                upperValue = max(lowerValue + minGap, min(1.0, raw))
                                onScrubChanged(true)
                            }
                            .onEnded { _ in
                                onScrubChanged(false)
                            }
                    )
            }
        }
    }
}
#endif
