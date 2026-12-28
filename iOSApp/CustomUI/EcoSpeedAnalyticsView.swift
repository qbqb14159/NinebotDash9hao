// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// UI 1：经济时速分析（按 5 km/h 稳态巡航区间统计 Wh/km 与预计续航，支持车辆/电池档案严格隔离）
struct EcoSpeedAnalyticsView: View {
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject var extStore: RideV3ExtensionStore

    @State private var selectedTimeRange: EcoSpeedTimeRange = .last90Days
    @State private var selectedProfileId: String? = nil
    @State private var report: EcoSpeedAnalyticsReport?
    @State private var isLoading = true
    @State private var selectedBinId: String? = nil

    private var taskKey: String {
        let storeRev = TripRecorderStore.shared.currentMutationRevision
        let metaCount = extStore.metadataRevision
        let profileKey = selectedProfileId ?? "__auto__"
        return "\(storeRev)-\(customStore.tripsContentRevision)-\(metaCount)-\(selectedTimeRange.rawValue)-\(profileKey)"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                filterBarCard

                if isLoading && report == nil {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在离线分析稳态巡航能耗…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .customNativeCard()
                } else if let report {
                    if !report.availableProfiles.isEmpty {
                        profileSelectorCard(report)
                    }

                    if let reason = report.insufficientDataReason {
                        insufficientNoticeCard(reason.message, notes: report.notes)
                    }

                    insightsSummaryCard(report)
                    speedEnergyChartCard(report)

                    if report.elevationQualityInsufficient {
                        elevationNoticeBanner
                    }

                    binsDetailListCard(report)

                    if !report.notes.isEmpty {
                        notesCard(report.notes)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("经济时速分析")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: taskKey) {
            await runAnalysis()
        }
    }

    // MARK: - Off-Main-Thread Cached Analysis

    private func runAnalysis() async {
        isLoading = true
        let trips = customStore.recordedTrips
        let meta = extStore.metadataByTripId
        let range = selectedTimeRange
        let filter = selectedProfileId
        let storeRev = TripRecorderStore.shared.currentMutationRevision
        let cache = customStore.ecoSpeedAnalyticsCache

        let computed = await Task.detached(priority: .userInitiated) {
            cache.analyze(
                trips: trips,
                metadataByTripId: meta,
                timeRange: range,
                profileFilter: EcoSpeedProfileFilter(profileSignature: filter),
                fallbackPackCapacityWh: nil,
                storeMutationRevision: storeRev
            )
        }.value

        guard !Task.isCancelled else { return }
        self.report = computed
        if selectedProfileId == nil, let active = computed.resolvedProfile?.id, computed.availableProfiles.count > 1 {
            self.selectedProfileId = active
        }
        self.isLoading = false
    }

    // MARK: - 1. Time Range Filter Bar

    private var filterBarCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "统计时间范围",
                systemImage: "clock.arrow.circlepath",
                trailingText: report.map { "\($0.analyzedTripCount) 趟 · \(String(format: "%.1f km", $0.totalSteadyDistanceKm))" },
                tint: .teal
            )

            Picker("时间范围", selection: $selectedTimeRange) {
                ForEach(EcoSpeedTimeRange.allCases, id: \.self) { range in
                    Text(range.displayName).tag(range)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 2. Vehicle / Battery Profile Selector (Only shown when > 1 profile exists)

    private func profileSelectorCard(_ r: EcoSpeedAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CustomCardHeader(
                title: "车辆与电池档案",
                systemImage: "battery.100percent.bolt",
                trailingText: "\(r.availableProfiles.count) 个档案",
                tint: .orange
            )
            Text("各档案分开统计。旧行程未指定电池？可在「设置 → 电池规格与动态续航」归并。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(r.availableProfiles) { profile in
                        let isSelected = (selectedProfileId ?? r.resolvedProfile?.id) == profile.id
                        Button {
                            selectedProfileId = profile.id
                            selectedBinId = nil
                        } label: {
                            HStack(spacing: 5) {
                                Text(profileDisplayLabel(profile))
                                    .font(.caption.weight(.semibold))
                                Text("(\(profile.tripCount)趟)")
                                    .font(.caption2.monospacedDigit())
                                    .opacity(0.8)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color.orange : Color(uiColor: .tertiarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 3. Key Insights Summary Card

    private func insightsSummaryCard(_ r: EcoSpeedAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CustomCardHeader(
                    title: "关键巡航洞察",
                    systemImage: "leaf.fill",
                    tint: .green
                )
                confidenceBadge(r.overallConfidence)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                insightTile(
                    title: "最低有效能耗区间",
                    primary: r.optimalBin?.displayLabel ?? "样本不足",
                    secondary: r.optimalBin?.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "需更多稳态巡航样本",
                    tint: r.optimalBin != nil ? .green : .secondary
                )
                insightTile(
                    title: "能耗明显增长区间",
                    primary: r.steepRiseBin?.displayLabel ?? "暂未检出",
                    secondary: r.steepRiseBin?.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "风阻拐点待样本确认",
                    tint: r.steepRiseBin != nil ? .orange : .secondary
                )
                insightTile(
                    title: "标称能量理论续航",
                    primary: r.optimalBin?.estimatedRangeKm.map { String(format: "%.0f km", $0) } ?? "--",
                    secondary: r.packCapacityWh.map { String(format: "按标称 %.0f Wh，未扣除限充影响", $0) } ?? "未确认电池总容量",
                    tint: r.optimalBin?.estimatedRangeKm != nil ? .blue : .secondary
                )
                insightTile(
                    title: "有效稳态总里程",
                    primary: String(format: "%.1f km", r.totalSteadyDistanceKm),
                    secondary: "有效时长 \(TripHistoryView.formatDuration(r.totalSteadyDurationSec))",
                    tint: .teal
                )
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func insightTile(title: String, primary: String, secondary: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(primary)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(secondary)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 4. Speed vs Energy Bar & Curve Chart

    private func speedEnergyChartCard(_ r: EcoSpeedAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "速度—能耗曲线（5 km/h 分档）",
                systemImage: "chart.bar.xaxis",
                trailingText: "\(r.bins.count) 个区间",
                tint: .blue
            )

            if r.bins.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("当前筛选条件下暂无有效稳态巡航区间数据")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                ecoSpeedChartCanvas(r)
                    .frame(height: 190)

                // Legend
                HStack(spacing: 14) {
                    legendDot(color: .green, label: "最低能耗")
                    legendDot(color: .blue, label: "可信区间")
                    legendDot(color: .orange, label: "明显增长")
                    legendDot(color: .secondary.opacity(0.45), label: "低样本")
                    Spacer()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func ecoSpeedChartCanvas(_ r: EcoSpeedAnalyticsReport) -> some View {
        let bins = r.bins
        let maxWh = max(20.0, (bins.compactMap(\.avgWhPerKm).max() ?? 50.0) * 1.18)
        let optimalId = r.optimalBin?.id
        let steepId = r.steepRiseBin?.id

        return GeometryReader { geo in
            let padTop: CGFloat = 22
            let padBottom: CGFloat = 24
            let chartH = max(40, geo.size.height - padTop - padBottom)
            let count = max(1, bins.count)
            let slotW = geo.size.width / CGFloat(count)
            let barW = min(28, max(10, slotW * 0.56))

            ZStack(alignment: .topLeading) {
                // Horizontal reference grid lines
                Canvas { ctx, size in
                    let gridSteps = 3
                    for i in 0...gridSteps {
                        let y = padTop + chartH * CGFloat(i) / CGFloat(gridSteps)
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                        ctx.stroke(path, with: .color(.secondary.opacity(0.15)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                    }

                    // Connecting trend polyline across credible bins
                    let crediblePts: [CGPoint] = bins.enumerated().compactMap { idx, bin -> CGPoint? in
                        guard bin.isCredible, let avgWh = bin.avgWhPerKm else { return nil }
                        let cx = slotW * (CGFloat(idx) + 0.5)
                        let ratio = min(1.0, max(0.0, avgWh / maxWh))
                        let y = padTop + chartH * (1.0 - CGFloat(ratio))
                        return CGPoint(x: cx, y: y)
                    }
                    if crediblePts.count >= 2 {
                        var line = Path()
                        line.move(to: crediblePts[0])
                        for pt in crediblePts.dropFirst() {
                            line.addLine(to: pt)
                        }
                        ctx.stroke(line, with: .color(.indigo.opacity(0.75)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                }

                // Interactive bars
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(bins) { bin in
                        let avgWh = bin.avgWhPerKm ?? 0.0
                        let ratio = min(1.0, max(0.05, avgWh / maxWh))
                        let barH = max(6, chartH * CGFloat(ratio))
                        let isSelected = selectedBinId == bin.id
                        let barColor: Color = {
                            if bin.id == optimalId { return .green }
                            if bin.id == steepId { return .orange }
                            if bin.isCredible { return .blue }
                            return .secondary.opacity(0.45)
                        }()

                        Button {
                            selectedBinId = (selectedBinId == bin.id) ? nil : bin.id
                        } label: {
                            VStack(spacing: 2) {
                                Spacer(minLength: 0)
                                Text(bin.avgWhPerKm.map { String(format: "%.0f", $0) } ?? "--")
                                    .font(.system(size: 9, weight: isSelected ? .bold : .medium).monospacedDigit())
                                    .foregroundStyle(isSelected ? barColor : .secondary)
                                    .lineLimit(1)
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(barColor.opacity(isSelected ? 1.0 : 0.82))
                                    .frame(width: barW, height: barH)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .strokeBorder(isSelected ? Color.primary : Color.clear, lineWidth: 1.2)
                                    )
                                Text("\(Int(bin.minSpeedKmh))")
                                    .font(.system(size: 9).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(height: 18)
                            }
                            .frame(width: slotW, height: geo.size.height)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }

    // MARK: - 5. Bins Detail List

    private func binsDetailListCard(_ r: EcoSpeedAnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "各速度区间明细",
                systemImage: "list.bullet.rectangle.portrait",
                trailingText: r.packCapacityWh != nil ? "按标称能量估算" : "无容量不估续航",
                tint: .indigo
            )

            if r.bins.isEmpty {
                Text("暂无满足稳态巡航过滤条件的分段数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(r.bins) { bin in
                    ecoBinDetailRow(
                        bin: bin,
                        isOptimal: bin.id == r.optimalBin?.id,
                        isSteep: bin.id == r.steepRiseBin?.id,
                        isHighlighted: selectedBinId == bin.id
                    )
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    @ViewBuilder
    private func ecoBinDetailRow(
        bin: EcoSpeedBinStat,
        isOptimal: Bool,
        isSteep: Bool,
        isHighlighted: Bool
    ) -> some View {
        let whText = bin.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "-- Wh/km"
        let whColor: Color = isOptimal ? .green : (isSteep ? .orange : .primary)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(bin.displayLabel)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                if isOptimal {
                    tagPill("最优", color: .green)
                } else if isSteep {
                    tagPill("陡升", color: .orange)
                }
                confidenceBadge(bin.confidence)
                Spacer()
                Text(whText)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(whColor)
            }

            HStack(spacing: 12) {
                Text(String(format: "里程 %.2f km", bin.effectiveDistanceKm))
                Text("时长 \(TripHistoryView.formatDuration(bin.effectiveDurationSec))")
                Text("样本 \(bin.sampleCount)")
                Spacer()
                if let rangeKm = bin.estimatedRangeKm {
                    Text(String(format: "续航 ~%.0f km", rangeKm))
                        .fontWeight(.semibold)
                        .foregroundStyle(.blue)
                } else {
                    Text("续航 --")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            if let p25 = bin.p25WhPerKm, let med = bin.medianWhPerKm, let p75 = bin.p75WhPerKm {
                Text(String(format: "能耗分布 P25 / 中位 / P75：%.1f / %.1f / %.1f Wh/km", p25, med, p75))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(
            isHighlighted ? Color.blue.opacity(0.10) : Color(uiColor: .tertiarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isHighlighted ? Color.blue.opacity(0.45) : Color.clear, lineWidth: 1)
        )
        .onTapGesture {
            selectedBinId = (selectedBinId == bin.id) ? nil : bin.id
        }
    }

    // MARK: - Notices & Badges

    private func insufficientNoticeCard(_ reason: String, notes: [String]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("当前样本不足以确认最优经济时速")
                    .font(.subheadline.weight(.semibold))
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.30), lineWidth: 0.75)
        )
    }

    private var elevationNoticeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "mountain.2.fill")
                .font(.caption)
                .foregroundStyle(.teal)
            Text("历史行程海拔质量不足，已自动退化为综合平路视角统计，不拆分上坡/下坡档位。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .customNativeCard(cornerRadius: 12)
    }

    private func notesCard(_ notes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CustomCardHeader(title: "分析说明", systemImage: "text.alignleft", tint: .secondary)
            ForEach(notes, id: \.self) { note in
                Text("• \(note)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func confidenceBadge(_ conf: EcoSpeedConfidence) -> some View {
        let color: Color = {
            switch conf {
            case .high: return .green
            case .medium: return .blue
            case .low: return .orange
            case .insufficient: return .secondary
            }
        }()
        return Text(conf.displayName)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func profileDisplayLabel(_ profile: EcoSpeedProfileDescriptor) -> String {
        var parts: [String] = []
        if let v = profile.vehicleName?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            parts.append(v)
        }
        if let b = profile.batteryProfileLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty {
            parts.append(b)
        }
        if let wh = profile.packCapacityWh, wh.isFinite, wh > 0,
           profile.batteryProfileLabel?.contains("Wh") != true {
            parts.append(String(format: "%.0fWh", wh))
        }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        if let uuid = profile.batteryDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty {
            return "电池 \(uuid.prefix(8))"
        }
        return "未指定电池"
    }

    private func tagPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color, in: Capsule())
            .foregroundStyle(.white)
    }
}
#endif
