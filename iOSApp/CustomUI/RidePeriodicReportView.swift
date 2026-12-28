// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 骑行周报 / 月报 / 年报主页面（全部本地计算，兼顾浅色与深色模式，支持历史周期切换与长图分享）
struct RidePeriodicReportView: View {
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject var extStore: RideV3ExtensionStore

    @State private var selectedKind: RideReportPeriodKind
    @State private var selectedPeriodKey: RideReportPeriodKey
    @State private var selectedTagFilter: String = ""
    @State private var availablePeriods: [RidePeriodicReportIndexItem] = []
    @State private var report: RidePeriodicReport?
    @State private var matchedTripsSnapshot: [RecordedTrip] = []
    @State private var requestGeneration: UInt64 = 0
    @State private var isComputingReport: Bool = true
    @State private var maskFootprintStartEnd: Bool = true
    @State private var showHistoryPicker: Bool = false
    @State private var showSharePoster: Bool = false

    init(
        customStore: CustomFeatureStore,
        extStore: RideV3ExtensionStore,
        initialKind: RideReportPeriodKind = .month
    ) {
        self.customStore = customStore
        self.extStore = extStore
        self._selectedKind = State(initialValue: initialKind)
        self._selectedPeriodKey = State(initialValue: RideReportPeriodKey.from(date: Date(), kind: initialKind))
    }

    private var tripsById: [String: RecordedTrip] {
        Dictionary(uniqueKeysWithValues: customStore.recordedTrips.map { ($0.id, $0) })
    }

    private var canStepForward: Bool {
        let current = RideReportPeriodKey.from(date: Date(), kind: selectedKind)
        return selectedPeriodKey < current
    }

    /// REPORT-06: Lightweight revision-driven fingerprint (O(1) on main thread, never hashes full track arrays per redraw).
    /// Reacts to any trip import/overwrite/content/track/speed/date mutation via `tripsContentRevision` and metadata edits via `metadataRevision`.
    private var reportInputFingerprint: String {
        "\(selectedKind.rawValue)|\(selectedPeriodKey.id)|\(selectedTagFilter)|\(maskFootprintStartEnd)|\(customStore.privacyZonesRevision)|\(extStore.electricityCostEnabled)|\(extStore.electricityPricePerKwh)|\(extStore.chargingEfficiency)|\(customStore.tripsContentRevision)|\(extStore.metadataRevision)|\(customStore.recordedTrips.count)"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                periodControlsCard

                if isComputingReport {
                    ProgressView("正在本地生成报告…")
                        .padding(.vertical, 36)
                } else if let report {
                    if report.summary.tripCount == 0 {
                        emptyPeriodCard(report)
                    } else {
                        heroSummaryCard(report)
                        energyAndCostCard(report)
                        trendsAndTimeCard(report)
                        batteryUsageCard(report)
                        if !report.personalRecords.isEmpty {
                            personalRecordsCard(report)
                        }
                        footprintCard(report)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("骑行周期报告")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSharePoster = true
                } label: {
                    Label("分享长图", systemImage: "square.and.arrow.up")
                }
                .disabled(isComputingReport || report == nil || (report?.summary.tripCount ?? 0) == 0)
            }
        }
        .sheet(isPresented: $showHistoryPicker) {
            historyPeriodPickerSheet
        }
        .sheet(isPresented: $showSharePoster) {
            if let report, !isComputingReport {
                RidePeriodicSharePosterView(
                    report: report,
                    matchedTrips: matchedTripsSnapshot,
                    customStore: customStore,
                    initialMaskStartEnd: maskFootprintStartEnd,
                    electricityCostEnabled: extStore.electricityCostEnabled
                )
            }
        }
        .onChange(of: selectedKind) { newKind in
            selectedPeriodKey = RideReportPeriodKey.from(date: Date(), kind: newKind)
        }
        .task(id: reportInputFingerprint) {
            await recomputeReport()
        }
    }

    // MARK: - Async Local Computation (REPORT-01 / REPORT-02 / REPORT-03)

    private func recomputeReport() async {
        requestGeneration &+= 1
        let gen = requestGeneration
        isComputingReport = true

        let trips = customStore.historyTrips
        let kind = selectedKind
        let key = selectedPeriodKey
        // REPORT-05: Strict tag-only filter (never matches vehicleSnapshotName)
        let filter = RideHistoryFilter(tag: selectedTagFilter.isEmpty ? nil : selectedTagFilter)
        let meta = extStore.metadataByTripId
        let price = extStore.electricityPricePerKwh
        let eff = extStore.chargingEfficiency
        let costEnabled = extStore.electricityCostEnabled
        let mask = maskFootprintStartEnd
        let policyRes = PrivacyZoneStore.shared.makePolicy(maskStartEndRegion: mask, startEndRadiusMeters: 300.0)
        let resolvedPolicy: PrivacyMaskingPolicy? = {
            if case .success(let p) = policyRes { return p }
            return nil
        }()
        let allowFootprint = (resolvedPolicy != nil)

        let result = await Task.detached(priority: .userInitiated) { () -> ([RidePeriodicReportIndexItem], RidePeriodicReport, [RecordedTrip]) in
            let index = RidePeriodicReportEngine.availablePeriods(
                trips: trips, kind: kind, filter: filter, metadataByTripId: meta
            )
            let rep = RidePeriodicReportEngine.generateReport(
                trips: trips,
                periodKey: key,
                filter: filter,
                metadataByTripId: meta,
                electricityPricePerKwh: price,
                chargingEfficiency: eff,
                enableElectricityCost: costEnabled,
                includeFootprint: allowFootprint,
                maskFootprintStartEnd: mask,
                privacyPolicy: resolvedPolicy
            )
            let idSet = Set(rep.matchedTripIds)
            let matched = trips.filter { idSet.contains($0.id) }
            return (index, rep, matched)
        }.value

        guard !Task.isCancelled, gen == requestGeneration else { return }
        self.availablePeriods = result.0
        self.report = result.1
        self.matchedTripsSnapshot = result.2
        self.isComputingReport = false
    }

    // MARK: - Controls Card

    private var periodControlsCard: some View {
        VStack(spacing: 10) {
            Picker("报告周期", selection: $selectedKind) {
                ForEach(RideReportPeriodKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                Button {
                    if let prev = selectedPeriodKey.previousKey() {
                        selectedPeriodKey = prev
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    showHistoryPicker = true
                } label: {
                    VStack(spacing: 1) {
                        HStack(spacing: 4) {
                            Text(selectedPeriodKey.title)
                                .font(.subheadline.weight(.bold))
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(selectedPeriodKey.dateRangeText())
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    if canStepForward, let next = selectedPeriodKey.nextKey() {
                        selectedPeriodKey = next
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canStepForward)
                .opacity(canStepForward ? 1.0 : 0.35)
            }

            if !extStore.allKnownTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterChip(title: "全部标签", isSelected: selectedTagFilter.isEmpty) {
                            selectedTagFilter = ""
                        }
                        ForEach(extStore.allKnownTags, id: \.self) { tag in
                            filterChip(title: "#\(tag)", isSelected: selectedTagFilter == tag) {
                                selectedTagFilter = (selectedTagFilter == tag) ? "" : tag
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? Color.blue : Color.secondary.opacity(0.14), in: Capsule())
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Empty State

    private func emptyPeriodCard(_ r: RidePeriodicReport) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("\(r.periodKey.title)暂无骑行记录")
                .font(.headline)
            Text("可点击顶部日期切换历史有记录的\(r.periodKey.kind.displayName)。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if availablePeriods.contains(where: { $0.tripCount > 0 }) {
                Button("查看历史报告列表") {
                    showHistoryPicker = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 16)
        .customNativeCard()
    }

    // MARK: - 1. Hero Summary Card

    private func heroSummaryCard(_ r: RidePeriodicReport) -> some View {
        let s = r.summary
        let cmp = r.comparison
        return VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: "\(r.periodKey.title)\(r.isInProgress ? "（进行中）" : "")",
                systemImage: "flag.checkered",
                trailingText: "\(s.tripCount) 趟",
                tint: .blue
            )

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", s.totalDistanceKm))
                    .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                Text("km")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                if let distDelta = cmp?.distanceDeltaRatio {
                    deltaBadge(ratio: distDelta, lowerIsBetter: false)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                kpiTile(
                    title: "骑行天数",
                    value: "\(r.activeRidingDays) 天",
                    sub: "连骑 \(r.longestStreakDays) 天",
                    delta: cmp?.activeDaysDeltaRatio
                )
                kpiTile(
                    title: "累计时长",
                    value: TripHistoryView.formatDuration(s.totalDurationSec),
                    sub: s.avgSpeedKmh.map { String(format: "均速 %.1f", $0) } ?? "--",
                    delta: cmp?.durationDeltaRatio
                )
                kpiTile(
                    title: "累计爬升",
                    value: String(format: "+%.0f m", s.totalElevationGainMeters),
                    sub: s.maxSpeedKmh.map { String(format: "极速 %.0f", $0) } ?? "--",
                    delta: nil
                )
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 2. Energy, Cost & Regen Card

    private func energyAndCostCard(_ r: RidePeriodicReport) -> some View {
        let e = r.energyAndCost
        let cmp = r.comparison
        return VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: "能耗、电费与动能回收",
                systemImage: "bolt.circle.fill",
                trailingText: e.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--",
                tint: .orange
            )

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                kpiTile(
                    title: "综合能耗",
                    value: e.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--",
                    sub: String(format: "净耗 %.0f Wh", e.totalNetWh),
                    delta: cmp?.avgWhPerKmDeltaRatio,
                    lowerIsBetter: true
                )
                if extStore.electricityCostEnabled {
                    kpiTile(
                        title: "电网侧估算电费",
                        value: e.gridSideCostYuan.map { String(format: "¥%.2f", $0) } ?? "--",
                        sub: e.batterySideCostYuan.map { String(format: "电池侧 ¥%.2f", $0) } ?? "无有效能耗",
                        delta: cmp?.gridCostDeltaRatio,
                        lowerIsBetter: true
                    )
                } else {
                    kpiTile(
                        title: "电费估算",
                        value: "已关闭",
                        sub: "可在车辆与扩展中开启",
                        delta: nil
                    )
                }
                kpiTile(
                    title: "动能回收",
                    value: String(format: "%.0f Wh", e.totalRegenWh),
                    sub: e.regenRatioPercent.map { String(format: "占放电 %.1f%%", $0) } ?? "--",
                    delta: cmp?.regenWhDeltaRatio
                )
                kpiTile(
                    title: "回收折算续航",
                    value: e.regenEquivalentKm.map { String(format: "+%.1f km", $0) } ?? "--",
                    sub: String(format: "总放电 %.0f Wh", e.totalConsumedWh),
                    delta: nil
                )
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 3. Trends & Time-of-Day Distribution

    private func trendsAndTimeCard(_ r: RidePeriodicReport) -> some View {
        let buckets = r.trends
        let displayBuckets: [RideTrendBucket] = {
            if r.periodKey.kind == .month {
                let nonZero = buckets.filter { $0.distanceKm > 0 }
                return nonZero.isEmpty ? Array(buckets.prefix(7)) : Array(nonZero.suffix(14))
            }
            return buckets
        }()
        let maxDist = max(1.0, displayBuckets.map(\.distanceKm).max() ?? 1.0)

        return VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: r.periodKey.kind == .year ? "月度里程分布" : "周期里程趋势",
                systemImage: "chart.bar.fill",
                trailingText: "\(r.activeRidingDays)/\(r.totalDaysInPeriod) 天活跃",
                tint: .indigo
            )

            HStack(alignment: .bottom, spacing: 5) {
                ForEach(displayBuckets) { b in
                    VStack(spacing: 3) {
                        Text(b.distanceKm > 0 ? String(format: "%.0f", b.distanceKm) : "")
                            .font(.system(size: 8).monospacedDigit())
                            .foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(b.distanceKm > 0 ? Color.blue.gradient : Color.secondary.opacity(0.18).gradient)
                            .frame(height: b.distanceKm > 0 ? max(6, CGFloat(b.distanceKm / maxDist) * 84) : 4)
                        Text(b.label)
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 116, alignment: .bottom)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("骑行时段分布")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(r.timeOfDayBuckets.filter { $0.tripCount > 0 }) { slot in
                    HStack(spacing: 8) {
                        Text(slot.slot.displayName)
                            .font(.caption2)
                            .frame(width: 92, alignment: .leading)
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.indigo.opacity(0.75))
                                .frame(width: max(4, geo.size.width * CGFloat(slot.ratio)), height: 8)
                                .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 14)
                        Text("\(slot.tripCount) 趟 · \(Int((slot.ratio * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 4. Battery Usage Card

    private func batteryUsageCard(_ r: RidePeriodicReport) -> some View {
        let bat = r.batteryUsage
        return VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "电池使用情况",
                systemImage: "battery.100percent.bolt",
                trailingText: "\(bat.batteries.count) 组记录",
                tint: .green
            )

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                kpiTile(
                    title: "最高压差",
                    value: bat.maxCellDeltaMv.map { "\($0) mV" } ?? "--",
                    sub: bat.maxCellDeltaMv == nil ? "无压差记录" : "峰值含短时尖峰",
                    delta: nil
                )
                kpiTile(
                    title: "最高电芯/MOS",
                    value: bat.maxCellTempC.map { String(format: "%.0f℃", $0) } ?? "--",
                    sub: bat.maxMosTempC.map { String(format: "MOS %.0f℃", $0) } ?? "--",
                    delta: nil
                )
                kpiTile(
                    title: "等效满循环",
                    value: bat.equivalentFullCycles.map { String(format: "%.2f 次", $0) } ?? "--",
                    sub: bat.highTempAlertCount > 0 ? "高温 \(bat.highTempAlertCount) 趟" : "周期增量",
                    delta: nil
                )
            }

            if bat.maxCellDeltaMv != nil {
                Text("压差 ≥50 mV · 尖峰 \(bat.cellDeltaSpikeCount) 趟 · 持续高压差 \(bat.weakCellAlertCount) 趟")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ForEach(bat.batteries, id: \.id) { entry in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.label)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text("\(entry.tripCount) 趟 · \(String(format: "%.1f km", entry.distanceKm)) · 放电 \(Int(entry.dischargedWh.rounded())) Wh")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(Int((entry.distanceShareRatio * 100).rounded()))%")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(entry.isUnbound ? Color.secondary : Color.green)
                }
                .padding(8)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Text(bat.cycleNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 5. Personal Records Card

    private func personalRecordsCard(_ r: RidePeriodicReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "本周期个人纪录",
                systemImage: "trophy.fill",
                trailingText: "\(r.personalRecords.count) 项",
                tint: .orange
            )

            ForEach(r.personalRecords) { rec in
                if let tripId = rec.tripId, let trip = tripsById[tripId] {
                    NavigationLink {
                        TripDetailView(trip: trip, customStore: customStore)
                    } label: {
                        recordRow(rec, navigable: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    recordRow(rec, navigable: false)
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func recordRow(_ rec: RidePeriodicPersonalRecord, navigable: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(rec.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    if rec.isAllTimePR {
                        Text("NEW PR")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(TripHistoryView.formatDateHeader(rec.achievedAt))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(rec.valueText)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.orange)
            if navigable {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 6. Footprint Preview Card

    private func footprintCard(_ r: RidePeriodicReport) -> some View {
        let fp = r.footprint
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                CustomCardHeader(
                    title: "本周期骑行足迹",
                    systemImage: "map.fill",
                    trailingText: "\(fp.includedTripCount) 条轨迹",
                    tint: .purple
                )
            }

            Toggle("隐藏起终点 300m 敏感区域", isOn: $maskFootprintStartEnd)
                .font(.caption)

            if !PrivacyZoneStore.shared.storageState.isHealthy {
                Label("隐私区域存储异常，已隐藏足迹轨迹防止泄露", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.vertical, 8)
            } else {
                let enabledZoneCount = PrivacyZoneStore.shared.enabledZones().count
                if enabledZoneCount > 0 || fp.privacyMaskedHiddenCount > 0 {
                    Text("已叠加 \(enabledZoneCount) 个自定义隐私区域\(fp.privacyMaskedHiddenCount > 0 ? "，已完整隐藏 \(fp.privacyMaskedHiddenCount) 条敏感/短途轨迹" : "")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if !fp.tracks.isEmpty {
                    PeriodicFootprintVectorCanvas(footprint: fp, isDarkCanvas: false)
                        .frame(height: 170)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    Text(
                        fp.privacyMaskedHiddenCount > 0
                            ? "本周期内 \(fp.privacyMaskedHiddenCount) 条轨迹已受隐私区域 / 300m 脱敏保护完全隐藏。"
                            : "本周期暂无可展示的有效 GPS 轨迹。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - History Period Picker Sheet

    private var historyPeriodPickerSheet: some View {
        NavigationStack {
            List(availablePeriods) { item in
                Button {
                    selectedPeriodKey = item.periodKey
                    showHistoryPicker = false
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.periodKey.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if item.isCurrentPeriod {
                                    Text("当前")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.blue.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.blue)
                                }
                            }
                            Text("\(item.dateRangeText) · \(item.activeDays) 天 · \(item.tripCount) 趟")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(String(format: "%.1f km", item.totalDistanceKm))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(item.periodKey == selectedPeriodKey ? .blue : .primary)
                    }
                }
            }
            .navigationTitle("历史\(selectedKind.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showHistoryPicker = false }
                }
            }
        }
    }

    // MARK: - Shared Tile & Delta Helpers

    private func kpiTile(
        title: String,
        value: String,
        sub: String,
        delta: Double?,
        lowerIsBetter: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            HStack(spacing: 4) {
                Text(sub)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                if let delta {
                    deltaText(ratio: delta, lowerIsBetter: lowerIsBetter)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func deltaBadge(ratio: Double, lowerIsBetter: Bool) -> some View {
        let pct = ratio * 100.0
        let good = lowerIsBetter ? (pct <= 0) : (pct >= 0)
        return Text(String(format: "环比 %@%.0f%%", pct >= 0 ? "+" : "", pct))
            .font(.caption2.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((good ? Color.green : Color.orange).opacity(0.15), in: Capsule())
            .foregroundStyle(good ? .green : .orange)
    }

    private func deltaText(ratio: Double, lowerIsBetter: Bool) -> some View {
        let pct = ratio * 100.0
        let good = lowerIsBetter ? (pct <= 0) : (pct >= 0)
        return Text(String(format: "%@%.0f%%", pct >= 0 ? "+" : "", pct))
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(good ? .green : .orange)
    }
}

/// Pure vector multi-track footprint renderer reused by both the in-app card and share long-image poster.
struct PeriodicFootprintVectorCanvas: View {
    let footprint: RidePeriodicFootprintSummary
    let isDarkCanvas: Bool

    var body: some View {
        Canvas { ctx, size in
            let rawSegments: [[(Double, Double)]] = footprint.tracks.flatMap { track in
                track.segments.compactMap { seg in
                    guard seg.count >= 2 else { return nil }
                    return seg.map { ($0.latitude, $0.longitude) }
                }
            }
            guard !rawSegments.isEmpty else { return }
            let unwrappedSegments = RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas(rawSegments)
            let allCoords = unwrappedSegments.flatMap { $0 }
            guard let minLat = allCoords.map(\.0).min(),
                  let maxLat = allCoords.map(\.0).max(),
                  let minLon = allCoords.map(\.1).min(),
                  let maxLon = allCoords.map(\.1).max() else {
                return
            }
            let pad: CGFloat = 16
            let avgLatRad = ((minLat + maxLat) * 0.5) * .pi / 180.0
            let cosLat = max(1e-4, cos(avgLatRad))
            let spanX = max(1e-5, (maxLon - minLon) * cosLat)
            let spanY = max(1e-5, maxLat - minLat)
            let w = size.width - pad * 2
            let h = size.height - pad * 2
            let scale = min(w / CGFloat(spanX), h / CGFloat(spanY))
            let offsetX = pad + (w - CGFloat(spanX) * scale) * 0.5
            let offsetY = pad + (h - CGFloat(spanY) * scale) * 0.5

            let strokeColor: Color = isDarkCanvas ? Color.cyan.opacity(0.62) : Color.blue.opacity(0.58)
            // REPORT-07 / REPORT-10: Stroke each unwrapped disconnected visible segment independently;
            // NEVER bridge across masked privacy regions or wrap 360° across the ±180° antimeridian.
            for segment in unwrappedSegments where segment.count >= 2 {
                var path = Path()
                for (idx, pt) in segment.enumerated() {
                    let x = offsetX + CGFloat((pt.1 - minLon) * cosLat) * scale
                    let y = offsetY + CGFloat(maxLat - pt.0) * scale
                    if idx == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(
                    path,
                    with: .color(strokeColor),
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}
#endif
