// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI
import UIKit

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 骑行周报 / 月报 / 年报分享长图生成器（本地离线渲染，支持深色仪表风 / 浅色简约风与隐私开关）
struct RidePeriodicSharePosterView: View {
    let report: RidePeriodicReport
    /// REPORT-01: Strictly immutable snapshot of trips matching `report.matchedTripIds` (never scans unfiltered trips).
    let matchedTrips: [RecordedTrip]
    @ObservedObject var customStore: CustomFeatureStore
    let electricityCostEnabled: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var useDarkStyle: Bool = true
    @State private var maskStartEndRegion: Bool
    @State private var hideBatteryDetails: Bool = false
    @State private var hideElectricityCost: Bool
    @State private var showPrivacyZonesSheet: Bool = false
    @State private var shareURL: CustomShareableURL?
    @State private var renderError: String?

    init(
        report: RidePeriodicReport,
        matchedTrips: [RecordedTrip],
        customStore: CustomFeatureStore = .shared,
        initialMaskStartEnd: Bool = true,
        electricityCostEnabled: Bool = true
    ) {
        self.report = report
        let allowedIds = Set(report.matchedTripIds)
        self.matchedTrips = matchedTrips.filter { allowedIds.contains($0.id) }
        self.customStore = customStore
        self.electricityCostEnabled = electricityCostEnabled
        self._maskStartEndRegion = State(initialValue: initialMaskStartEnd)
        self._hideElectricityCost = State(initialValue: !electricityCostEnabled)
    }

    private var privacyPolicyResult: Result<PrivacyMaskingPolicy, PrivacyZoneStoreError> {
        let _ = customStore.privacyZonesRevision
        return PrivacyZoneStore.shared.makePolicy(
            maskStartEndRegion: maskStartEndRegion,
            startEndRadiusMeters: 300.0
        )
    }

    private var activeCustomZoneCount: Int {
        if case .success(let p) = privacyPolicyResult { return p.enabledCustomZones.count }
        return 0
    }

    private var activeFootprint: RidePeriodicFootprintSummary {
        // Strictly recompute privacy masking over `matchedTrips` snapshot only (fail-closed if storage unhealthy).
        switch privacyPolicyResult {
        case .success(let policy):
            return RidePeriodicReportEngine.buildFootprint(
                trips: matchedTrips,
                privacyPolicy: policy
            )
        case .failure:
            return RidePeriodicFootprintSummary(
                tracks: [],
                includedTripCount: 0,
                privacyMaskedHiddenCount: matchedTrips.count,
                minLatitude: nil,
                maxLatitude: nil,
                minLongitude: nil,
                maxLongitude: nil
            )
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    posterLongImageCanvas
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("长图样式与隐私选项")
                            .font(.subheadline.weight(.semibold))
                        Picker("长图主题", selection: $useDarkStyle) {
                            Text("深色仪表风").tag(true)
                            Text("浅色简约风").tag(false)
                        }
                        .pickerStyle(.segmented)

                        Toggle("隐藏起终点 300m 敏感区域", isOn: $maskStartEndRegion)
                        HStack {
                            Label(
                                activeCustomZoneCount > 0
                                    ? "自定义隐私区域（已启用 \(activeCustomZoneCount) 个）"
                                    : "自定义隐私区域（未设置）",
                                systemImage: "lock.shield"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Spacer()
                            Button("管理") {
                                showPrivacyZonesSheet = true
                            }
                            .font(.caption.weight(.semibold))
                        }
                        Toggle("隐藏电池设备与配置明细", isOn: $hideBatteryDetails)
                        if electricityCostEnabled {
                            Toggle("隐藏估算电费金额", isOn: $hideElectricityCost)
                        }
                    }
                    .font(.subheadline)
                    .padding(14)
                    .customNativeCard()

                    Button {
                        exportLongPosterPNG()
                    } label: {
                        Label("生成高清分享长图", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("分享\(report.periodKey.kind.displayName)长图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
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

    // MARK: - Poster Canvas

    private var posterLongImageCanvas: some View {
        let primaryText: Color = useDarkStyle ? .white : Color(red: 0.08, green: 0.11, blue: 0.17)
        let secondaryText: Color = useDarkStyle ? .white.opacity(0.68) : Color(red: 0.35, green: 0.41, blue: 0.50)
        let accentColor: Color = useDarkStyle ? .cyan : .blue
        let tileBg: Color = useDarkStyle ? .white.opacity(0.08) : Color(red: 0.94, green: 0.96, blue: 0.98)
        let fp = activeFootprint
        let s = report.summary
        let e = report.energyAndCost

        return VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("九号仪表投屏 · 骑行\(report.periodKey.kind.displayName)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accentColor)
                    Text("\(report.periodKey.title) · \(report.dateRangeText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(secondaryText)
                }
                Spacer()
                if maskStartEndRegion || activeCustomZoneCount > 0 {
                    Text(activeCustomZoneCount > 0 ? "隐私区域已脱敏" : "起终点已脱敏")
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(tileBg, in: Capsule())
                        .foregroundStyle(secondaryText)
                }
            }

            // Footprint Box
            ZStack {
                if !fp.tracks.isEmpty {
                    PeriodicFootprintVectorCanvas(footprint: fp, isDarkCanvas: useDarkStyle)
                } else {
                    let isHidden = (maskStartEndRegion || activeCustomZoneCount > 0 || fp.privacyMaskedHiddenCount > 0)
                    VStack(spacing: 4) {
                        Image(systemName: isHidden ? "eye.slash.fill" : "map")
                            .foregroundStyle(secondaryText)
                        Text(isHidden ? "轨迹已受隐私脱敏保护隐藏" : "无 GPS 足迹数据")
                            .font(.caption2)
                            .foregroundStyle(secondaryText)
                    }
                }
            }
            .frame(width: 320, height: 150)
            .background(tileBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            // Hero Distance & Active Days
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.1f", s.totalDistanceKm))
                    .font(.system(size: 42, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(primaryText)
                Text("km")
                    .font(.headline)
                    .foregroundStyle(secondaryText)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(report.activeRidingDays) 天 · \(s.tripCount) 趟")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(primaryText)
                    if let d = report.comparison?.distanceDeltaRatio {
                        let pct = d * 100.0
                        Text(String(format: "里程环比 %@%.0f%%", pct >= 0 ? "+" : "", pct))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(pct >= 0 ? .green : .orange)
                    } else {
                        Text("累计 \(TripHistoryView.formatDuration(s.totalDurationSec))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(secondaryText)
                    }
                }
            }

            // 6-Grid Core Metrics
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                posterTile("累计时长", TripHistoryView.formatDuration(s.totalDurationSec), primaryText, secondaryText, tileBg)
                posterTile("综合能耗", e.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--", primaryText, secondaryText, tileBg)
                posterTile("动能回收", String(format: "%.0f Wh", e.totalRegenWh), primaryText, secondaryText, tileBg)
                posterTile("回收折算", e.regenEquivalentKm.map { String(format: "+%.1f km", $0) } ?? "--", primaryText, secondaryText, tileBg)
                if electricityCostEnabled && !hideElectricityCost {
                    posterTile("估算电费", e.gridSideCostYuan.map { String(format: "¥%.2f", $0) } ?? "--", primaryText, secondaryText, tileBg)
                } else {
                    posterTile("累计爬升", String(format: "+%.0f m", s.totalElevationGainMeters), primaryText, secondaryText, tileBg)
                }
                posterTile("最高极速", s.maxSpeedKmh.map { String(format: "%.1f km/h", $0) } ?? "--", primaryText, secondaryText, tileBg)
            }

            // Mini Trend Bar Chart
            let bars: [RideTrendBucket] = {
                if report.periodKey.kind == .month {
                    let nz = report.trends.filter { $0.distanceKm > 0 }
                    return Array(nz.suffix(12))
                }
                return report.trends
            }()
            if !bars.isEmpty {
                let maxD = max(1.0, bars.map(\.distanceKm).max() ?? 1.0)
                VStack(alignment: .leading, spacing: 6) {
                    Text(report.periodKey.kind == .year ? "月度里程走势" : "周期里程走势")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(secondaryText)
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(bars) { b in
                            VStack(spacing: 2) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(b.distanceKm > 0 ? accentColor : secondaryText.opacity(0.25))
                                    .frame(height: b.distanceKm > 0 ? max(5, CGFloat(b.distanceKm / maxD) * 48) : 3)
                                Text(b.label)
                                    .font(.system(size: 8).monospacedDigit())
                                    .foregroundStyle(secondaryText)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 64, alignment: .bottom)
                }
                .padding(10)
                .background(tileBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Personal Records Highlights
            if !report.personalRecords.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("周期亮点纪录")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(secondaryText)
                    ForEach(report.personalRecords.prefix(3)) { rec in
                        HStack {
                            Text(rec.title)
                                .font(.caption2)
                                .foregroundStyle(secondaryText)
                            Spacer()
                            Text(rec.valueText)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(10)
                .background(tileBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Battery Summary (Optional)
            if !hideBatteryDetails {
                HStack {
                    Text("电池极值")
                        .font(.caption2)
                        .foregroundStyle(secondaryText)
                    Spacer()
                    let deltaStr = report.batteryUsage.maxCellDeltaMv.map { "压差 \($0)mV" } ?? "压差 --"
                    let tempStr = report.batteryUsage.maxCellTempC.map { String(format: "电芯 %.0f℃", $0) } ?? "温度 --"
                    Text("\(deltaStr) · \(tempStr)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(primaryText)
                }
            }

            // Footer
            HStack {
                Text("全部数据本地离线计算生成")
                    .font(.system(size: 10))
                    .foregroundStyle(secondaryText)
                Spacer()
                Text("NinebotDash9hao")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accentColor)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(
            Group {
                if useDarkStyle {
                    LinearGradient(
                        colors: [Color(red: 0.06, green: 0.09, blue: 0.16), Color(red: 0.11, green: 0.16, blue: 0.26)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                } else {
                    Color.white
                }
            }
        )
    }

    private func posterTile(_ title: String, _ value: String, _ primary: Color, _ secondary: Color, _ bg: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(secondary)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @MainActor
    private func exportLongPosterPNG() {
        let renderer = ImageRenderer(content: posterLongImageCanvas)
        renderer.scale = 3.0
        guard let img = renderer.uiImage, let png = img.pngData() else {
            renderError = "无法渲染分享长图。"
            return
        }
        let safeId = report.periodKey.id.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ride_report_\(safeId).png")
        do {
            try png.write(to: url, options: .atomic)
            shareURL = CustomShareableURL(url: url)
        } catch {
            renderError = error.localizedDescription
        }
    }
}
#endif
