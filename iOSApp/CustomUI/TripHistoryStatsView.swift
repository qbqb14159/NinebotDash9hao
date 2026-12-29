// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import MapKit
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

// MARK: - Phase 3: History Stats, Calendar, Trends, Records, Common Routes & Footprint Map

struct TripHistoryStatsView: View {
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject var extStore: RideV3ExtensionStore

    @State private var selectedPeriodIndex: Int = 1 // 0:本周, 1:本月, 2:今年, 3:全部
    @State private var selectedTagFilter: String = ""
    @State private var report: RideHistoryStatsReport?
    @State private var commonRoutes: [RideCommonRouteCluster] = []
    @State private var showFootprintMap = false
    @State private var selectedDayKey: String?

    private var selectedPeriod: RideHistoryPeriod {
        switch selectedPeriodIndex {
        case 0: return .week
        case 1: return .month
        case 2: return .year
        default: return .all
        }
    }

    private var tripsById: [String: RecordedTrip] {
        Dictionary(uniqueKeysWithValues: customStore.recordedTrips.map { ($0.id, $0) })
    }

    var body: some View {
        VStack(spacing: 14) {
            // Periodic Report Entry Banner (Week / Month / Year)
            NavigationLink {
                RidePeriodicReportView(customStore: customStore, extStore: extStore, initialKind: .month)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.text.image.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.blue)
                        .frame(width: 34, height: 34)
                        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("骑行周报 / 月报 / 年报")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("查看历史周期报告、环比趋势、电池统计与分享长图")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(14)
                .customNativeCard()
            }
            .buttonStyle(.plain)

            // Eco-Speed Analytics Entry Banner (UI 1)
            NavigationLink {
                EcoSpeedAnalyticsView(customStore: customStore, extStore: extStore)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "leaf.arrow.circlepath")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.green)
                        .frame(width: 34, height: 34)
                        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("经济时速分析")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("按 5 km/h 巡航区间统计 Wh/km、最优经济车速与预计续航")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(14)
                .customNativeCard()
            }
            .buttonStyle(.plain)

            // Period & Tag Filters
            VStack(spacing: 10) {
                Picker("周期", selection: $selectedPeriodIndex) {
                    Text("本周").tag(0)
                    Text("本月").tag(1)
                    Text("今年").tag(2)
                    Text("全部").tag(3)
                }
                .pickerStyle(.segmented)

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

            if let report {
                periodSummaryCard(report)
                TripHistoryArrivalAccuracyCardView(
                    records: customStore.arrivalReviews,
                    activeTripIds: Set(customStore.recordedTrips.map(\.id))
                )
                if !report.trends.isEmpty {
                    trendBarCard(report.trends)
                }
                if !report.calendarDays.isEmpty {
                    calendarHeatmapCard(report.calendarDays)
                }
                if !report.personalRecords.isEmpty {
                    personalRecordsCard(report.personalRecords)
                }
                commonRoutesCard
                footprintMapCard
            } else {
                ProgressView("正在聚合统计…")
                    .padding(.vertical, 30)
            }
        }
        .task(id: "\(customStore.tripsContentRevision)-\(extStore.metadataRevision)-\(selectedPeriodIndex)-\(selectedTagFilter)-\(extStore.electricityPricePerKwh)-\(extStore.chargingEfficiency)-\(extStore.manualRoutes.count)") {
            await recompute()
        }
    }

    private func recompute() async {
        let trips = customStore.historyTrips
        let period = selectedPeriod
        let filter = RideHistoryFilter(vehicleOrTag: selectedTagFilter.isEmpty ? nil : selectedTagFilter)
        let meta = extStore.metadataByTripId
        let manualRoutes = extStore.manualRoutes
        let price = extStore.electricityPricePerKwh
        let eff = extStore.chargingEfficiency

        let result = await Task.detached(priority: .userInitiated) { () -> (RideHistoryStatsReport, [RideCommonRouteCluster]) in
            let stats = RideHistoryAnalyzer.analyze(
                trips: trips, period: period, filter: filter,
                metadataByTripId: meta, electricityPricePerKwh: price, chargingEfficiency: eff
            )
            let routes = RideHistoryAnalyzer.matchCommonRoutes(
                trips: trips, manualRoutes: manualRoutes, metadataByTripId: meta
            )
            return (stats, routes)
        }.value

        guard !Task.isCancelled else { return }
        self.report = result.0
        self.commonRoutes = result.1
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

    // MARK: - Period Summary & MoM Delta

    private func periodSummaryCard(_ r: RideHistoryStatsReport) -> some View {
        let cur = r.current
        let cmp = r.comparison
        return VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: "\(selectedPeriod.displayName)骑行汇总",
                systemImage: "chart.bar.xaxis",
                trailingText: "\(cur.tripCount) 趟",
                tint: .blue
            )

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                summaryTile("总里程", String(format: "%.1f km", cur.totalDistanceKm), delta: cmp?.distanceDeltaRatio)
                summaryTile("总时长", TripHistoryView.formatDuration(cur.totalDurationSec), delta: cmp?.durationDeltaRatio)
                summaryTile("平均能耗", cur.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--", delta: cmp?.avgWhPerKmDeltaRatio, lowerIsBetter: true)
                summaryTile("估算电费", cur.estimatedElectricityCostYuan.map { String(format: "¥%.2f", $0) } ?? "--", delta: nil)
                summaryTile("总净耗电 / 回充", String(format: "%.0f / %.0f Wh", cur.totalNetWh, cur.totalRegenWh), delta: nil)
                summaryTile("累计爬升 / 极速", String(format: "+%.0fm · %.0fkm/h", cur.totalElevationGainMeters, cur.maxSpeedKmh ?? 0), delta: nil)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func summaryTile(_ title: String, _ value: String, delta: Double?, lowerIsBetter: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
            if let delta {
                let pct = delta * 100.0
                let isGood = lowerIsBetter ? (pct <= 0) : (pct >= 0)
                Text(String(format: "环比 %@%.0f%%", pct >= 0 ? "+" : "", pct))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isGood ? .green : .orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Trend Bars

    private func trendBarCard(_ buckets: [RideTrendBucket]) -> some View {
        let recent = Array(buckets.suffix(12))
        let maxDist = max(1.0, recent.map(\.distanceKm).max() ?? 1.0)
        return VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(title: "里程与能耗趋势", systemImage: "chart.xyaxis.line", trailingText: "近 \(recent.count) 期", tint: .indigo)

            HStack(alignment: .bottom, spacing: 6) {
                ForEach(recent) { b in
                    VStack(spacing: 4) {
                        Text(String(format: "%.0f", b.distanceKm))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.blue.gradient)
                            .frame(height: max(6, CGFloat(b.distanceKm / maxDist) * 86))
                        Text(String(b.label.suffix(5)))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 120, alignment: .bottom)
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Calendar Heatmap

    private func calendarHeatmapCard(_ days: [RideCalendarDayBucket]) -> some View {
        let recent = Array(days.suffix(28))
        let maxDist = max(1.0, recent.map(\.distanceKm).max() ?? 1.0)
        return VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(title: "骑行日历热力", systemImage: "calendar", trailingText: "\(days.count) 个骑行日", tint: .green)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                ForEach(recent) { day in
                    let intensity = min(1.0, max(0.18, day.distanceKm / maxDist))
                    Button {
                        selectedDayKey = (selectedDayKey == day.dayKey) ? nil : day.dayKey
                    } label: {
                        VStack(spacing: 2) {
                            Text(String(day.dayKey.suffix(2)))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                            Text(String(format: "%.0fk", day.distanceKm))
                                .font(.system(size: 8).monospacedDigit())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.green.opacity(intensity), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .foregroundStyle(intensity > 0.55 ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let key = selectedDayKey, let day = days.first(where: { $0.dayKey == key }) {
                HStack {
                    Text("\(day.dayKey) · \(day.tripCount) 趟 · \(String(format: "%.2f km", day.distanceKm)) · \(TripHistoryView.formatDuration(day.durationSec))")
                        .font(.caption.monospacedDigit())
                    Spacer()
                    if let wh = day.avgWhPerKm {
                        Text(String(format: "%.1f Wh/km", wh))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.orange)
                    }
                }
                .padding(8)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Personal Records

    private func personalRecordsCard(_ records: [RidePersonalRecord]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(title: "个人纪录", systemImage: "trophy.fill", trailingText: "点击直达行程", tint: .orange)

            ForEach(records) { rec in
                if let trip = tripsById[rec.tripId] {
                    NavigationLink {
                        TripDetailView(trip: trip, customStore: customStore)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.title).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                                Text(TripHistoryView.formatDateHeader(rec.achievedAt)).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(rec.valueText).font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.orange)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Common Routes

    private var commonRoutesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "常用路线对比",
                systemImage: "point.3.connected.trianglepath.dotted",
                trailingText: "\(commonRoutes.count) 条",
                tint: .teal
            )

            if commonRoutes.isEmpty {
                Text("当同一通勤或跑山路线积累 2 趟以上，或在行程详情页点击「设为常用路线」后，将在此自动对比历次耗时与能耗。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(commonRoutes) { cluster in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(cluster.name).font(.subheadline.weight(.semibold))
                            if cluster.isManual {
                                Text("手动").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.teal.opacity(0.15), in: Capsule()).foregroundStyle(.teal)
                            }
                            Spacer()
                            Text("\(cluster.rideCount) 趟").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 12) {
                            Text(String(format: "中位 %.1f km", cluster.medianDistanceKm))
                            if let bestT = cluster.fastestDurationSec {
                                Text("最快 \(TripHistoryView.formatDuration(bestT))")
                            }
                            if let bestWh = cluster.bestWhPerKm {
                                Text(String(format: "最低 %.1f Wh/km", bestWh))
                            }
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                        ForEach(cluster.entries.prefix(4)) { entry in
                            HStack(spacing: 8) {
                                Text(TripHistoryView.formatDateHeader(entry.startedAt).prefix(10))
                                    .font(.caption2.monospacedDigit())
                                Text(entry.direction == .forward ? "去程" : "返程")
                                    .font(.caption2)
                                    .foregroundStyle(entry.direction == .forward ? .blue : .purple)
                                Spacer()
                                Text(TripHistoryView.formatDuration(entry.durationSec))
                                    .font(.caption2.monospacedDigit())
                                Text(entry.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.orange)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(10)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Multi-Trip Footprint Map

    private var footprintMapCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CustomCardHeader(title: "历史足迹叠加图", systemImage: "map.circle.fill", trailingText: "最多近 40 趟", tint: .purple)
                Spacer()
                Button(showFootprintMap ? "收起" : "展开") {
                    withAnimation { showFootprintMap.toggle() }
                }
                .font(.caption.weight(.semibold))
            }

            if showFootprintMap {
                MultiTripFootprintMapView(trips: Array(customStore.recordedTrips.prefix(40)))
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }
}

// MARK: - Phase 7: Vehicle & Extensions Tab (Battery Health Trend, Mod Compare, Maintenance, Electricity Tariff)

struct TripCellDeltaPeak: Sendable {
    let event: RideCellDeltaEvent
    var category: String { event == .sustained ? "持续高压差" : "压差尖峰" }
    let millivolts: Int
    let sample: TripTrackPoint?

    var details: String {
        guard let sample else { return "未记录峰值采样，时间和位置未知" }
        let time = Date(timeIntervalSince1970: sample.timestamp).formatted(date: .numeric, time: .standard)
        return sample.hasValidCoordinate ? time : "\(time) · 该点无定位"
    }
}

private struct CellDeltaAlert: Identifiable, Sendable {
    let trip: RecordedTrip
    let peak: TripCellDeltaPeak
    var id: String { trip.id }

    static func alerts(for trips: [RecordedTrip], health: RideBatteryLongTermHealthSummary) -> [Self] {
        guard health.weakCellAlertCount + health.cellDeltaSpikeCount > 0 else { return [] }
        var peaks: [String: (Int, RideCellDeltaEvent)] = [:]
        for point in health.points {
            if let peak = point.maxCellDeltaMv, let event = point.cellDeltaEvent {
                peaks[point.tripId] = (peak, event)
            }
        }
        return trips.compactMap { trip -> Self? in
            guard let (peak, event) = peaks[trip.id] else { return nil }
            // The archive can retain a peak not present in the saved track.
            let sample = trip.trackPoints.first {
                $0.cellDeltaMv == peak && $0.timestamp.isFinite && $0.timestamp > 0
            }
            return Self(trip: trip, peak: TripCellDeltaPeak(event: event, millivolts: peak, sample: sample))
        }.sorted { $0.trip.summary.startedAt > $1.trip.summary.startedAt }
    }
}

struct TripVehicleExtensionsView: View {
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject var extStore: RideV3ExtensionStore

    @State private var selectedBatteryFilter: String = ""
    @State private var batteryHealth: (filter: String, summary: RideBatteryLongTermHealthSummary, alerts: [CellDeltaAlert])?
    @State private var newMaintTitle = ""
    @State private var newMaintInterval = "1000"
    @State private var showAddMaint = false

    private var cumulativeKm: Double {
        customStore.recordedTrips.reduce(0.0) { $0 + $1.summary.distanceKm }
    }

    private var healthTaskKey: String {
        "\(customStore.tripsContentRevision)-\(selectedBatteryFilter)-\(extStore.metadataRevision)"
    }

    private func recomputeBatteryHealth() async {
        let trips = customStore.recordedTrips
        let meta = extStore.metadataByTripId
        let filter = selectedBatteryFilter
        let computed = await Task.detached(priority: .userInitiated) {
            let summary = RideProAnalyzer.analyzeBatteryLongTermHealth(
                trips: trips,
                nominalPackWh: nil,
                metadataByTripId: meta,
                selectedBatteryLabel: filter.isEmpty ? nil : filter
            )
            return (filter: filter, summary: summary, alerts: CellDeltaAlert.alerts(for: trips, health: summary))
        }.value
        guard !Task.isCancelled else { return }
        batteryHealth = computed
    }

    private var modComparisonGroups: [(tag: String, count: Int, avgWhPerKm: Double?, maxSpeed: Double)] {
        var grouped: [String: [RecordedTrip]] = [:]
        for t in customStore.historyTrips {
            if let mod = extStore.metadata(for: t.id).modTag, !mod.isEmpty {
                grouped[mod, default: []].append(t)
            }
        }
        return grouped.keys.sorted().map { tag in
            let list = grouped[tag] ?? []
            let energyValid = list.filter { $0.summary.distanceKm >= 0.1 && ($0.summary.consumedWh > 0.01 || $0.summary.regenWh > 0.01) }
            let validKm = energyValid.reduce(0.0) { $0 + $1.summary.distanceKm }
            let netWh = energyValid.reduce(0.0) { $0 + ($1.summary.consumedWh - $1.summary.regenWh) }
            let avgWh = (validKm >= 0.1 && netWh > 0.01) ? (netWh / validKm) : nil
            let maxSpd = list.map(\.summary.maxSpeedKmh).max() ?? 0
            return (tag, list.count, avgWh, maxSpd)
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            electricityTariffCard
            batteryHealthTrendCard
            modComparisonCard
            maintenanceRemindersCard
        }
        .task(id: healthTaskKey) {
            await recomputeBatteryHealth()
        }
    }

    private var electricityTariffCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(title: "电费估算参数", systemImage: "yensign.circle.fill", tint: .green)
            Toggle("启用行程电费估算", isOn: $extStore.electricityCostEnabled)
                .font(.subheadline)

            if extStore.electricityCostEnabled {
                HStack {
                    Text(String(format: "电价：¥%.2f / kWh", extStore.electricityPricePerKwh))
                        .font(.caption.monospacedDigit())
                    Spacer()
                    Stepper("", value: $extStore.electricityPricePerKwh, in: 0.30...4.00, step: 0.10)
                        .labelsHidden()
                }
                HStack {
                    Text(String(format: "充电效率：%.0f%%（电网侧换算）", extStore.chargingEfficiency * 100))
                        .font(.caption.monospacedDigit())
                    Spacer()
                    Stepper("", value: $extStore.chargingEfficiency, in: 0.70...0.98, step: 0.02)
                        .labelsHidden()
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var batteryHealthTrendCard: some View {
        let knownBatteries = extStore.allKnownBatteryLabels
        let health = batteryHealth?.filter == selectedBatteryFilter ? batteryHealth : nil
        return VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "电池长期健康趋势",
                systemImage: "battery.100.bolt",
                trailingText: health.map { "\($0.summary.tripCount) 趟样本" } ?? "计算中…",
                tint: .orange
            )

            if !knownBatteries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button {
                            selectedBatteryFilter = ""
                        } label: {
                            Text("全部电池")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(selectedBatteryFilter.isEmpty ? Color.orange : Color.secondary.opacity(0.14), in: Capsule())
                                .foregroundStyle(selectedBatteryFilter.isEmpty ? .white : .primary)
                        }
                        .buttonStyle(.plain)

                        ForEach(knownBatteries, id: \.self) { label in
                            Button {
                                selectedBatteryFilter = (selectedBatteryFilter == label) ? "" : label
                            } label: {
                                Text(label)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(selectedBatteryFilter == label ? Color.orange : Color.secondary.opacity(0.14), in: Capsule())
                                    .foregroundStyle(selectedBatteryFilter == label ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if let health {
                let h = health.summary
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("等效满循环").font(.caption2).foregroundStyle(.secondary)
                        Text(h.equivalentFullCycles.map { String(format: "%.1f 次", $0) } ?? "需确认容量")
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("高温 ≥55℃").font(.caption2).foregroundStyle(.secondary)
                        Text("\(h.highTempAlertCount) 趟")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(h.highTempAlertCount > 0 ? .red : .green)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    deltaLink(.spike, count: h.cellDeltaSpikeCount, alerts: health.alerts, filter: health.filter)
                    deltaLink(.sustained, count: h.weakCellAlertCount, alerts: health.alerts, filter: health.filter)
                }

                Text("压差 ≥50 mV：连续至少 3 次读数、跨度至少 4 秒才计入持续高压差。其余计入尖峰，同一趟只计一次。")
                    .font(.caption2).foregroundStyle(.secondary)
                Text(h.note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("正在离线分析电池长期健康…")
                    .font(.caption2)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func deltaLink(_ event: RideCellDeltaEvent, count: Int, alerts: [CellDeltaAlert], filter: String) -> some View {
        let title = event == .sustained ? "持续高压差" : "压差尖峰"
        return NavigationLink {
            cellDeltaAlertList(alerts.filter { $0.peak.event == event }, filter: filter, title: title)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption2).foregroundStyle(.secondary)
                    Text("\(count) 趟")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(count == 0 ? Color.secondary : (event == .sustained ? .orange : .blue))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(8)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }

    private func cellDeltaAlertList(_ alerts: [CellDeltaAlert], filter: String, title: String) -> some View {
        List {
            Section(filter.isEmpty ? "全部电池" : filter) {
                if alerts.isEmpty {
                    Text("当前筛选下没有\(title)记录").foregroundStyle(.secondary)
                }
                ForEach(alerts) { alert in
                    NavigationLink {
                        TripDetailView(trip: alert.trip, customStore: customStore, cellDeltaPeak: alert.peak)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(TripHistoryView.formatDateHeader(alert.trip.summary.startedAt)) 出发")
                                .font(.subheadline.weight(.semibold))
                            Text("峰值 \(alert.peak.millivolts) mV")
                                .font(.subheadline.bold().monospacedDigit())
                                .foregroundStyle(.orange)
                            Text(alert.peak.details).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var modComparisonCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(title: "改装配置对照", systemImage: "wrench.and.screwdriver.fill", tint: .purple)
            if modComparisonGroups.isEmpty {
                Text("在行程详情页的「标签与车辆快照」中填写改装标签（如「原厂胎」「半热熔」「高功率控」）后，将自动横向对比不同配置的能耗与极速。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(modComparisonGroups, id: \.tag) { g in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.tag).font(.subheadline.weight(.semibold))
                            Text("\(g.count) 趟记录").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(g.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--")
                                .font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(.orange)
                            Text(String(format: "极速 %.1f km/h", g.maxSpeed))
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var maintenanceRemindersCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CustomCardHeader(
                    title: "里程保养提醒",
                    systemImage: "checklist",
                    trailingText: String(format: "累计 %.0f km", cumulativeKm),
                    tint: .blue
                )
                Spacer()
                Button {
                    showAddMaint.toggle()
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }

            if showAddMaint {
                HStack(spacing: 8) {
                    TextField("保养项目名", text: $newMaintTitle)
                        .textFieldStyle(.roundedBorder)
                    TextField("周期km", text: $newMaintInterval)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                    Button("添加") {
                        let km = RideMaintenanceReminder.sanitizedIntervalKm(Double(newMaintInterval) ?? 1000)
                        extStore.addMaintenanceReminder(title: newMaintTitle, intervalKm: km, currentCumulativeKm: cumulativeKm, notes: "")
                        newMaintTitle = ""
                        showAddMaint = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            ForEach(extStore.maintenanceReminders) { item in
                let rem = item.remainingKm(currentCumulativeKm: cumulativeKm)
                let prog = item.progressRatio(currentCumulativeKm: cumulativeKm)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(item.title).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(rem <= 0 ? "已到期" : String(format: "剩余 %.0f km", rem))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(rem <= 0 ? .red : (rem < 150 ? .orange : .secondary))
                    }
                    ProgressView(value: prog)
                        .tint(rem <= 0 ? .red : (rem < 150 ? .orange : .blue))
                    HStack {
                        Text(item.notes.isEmpty ? String(format: "周期 %.0f km", RideMaintenanceReminder.sanitizedIntervalKm(item.intervalKm)) : item.notes)
                            .font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Button("标记已保养") {
                            extStore.markMaintenanceServiced(id: item.id, currentCumulativeKm: cumulativeKm)
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(10)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(14)
        .customNativeCard()
    }
}

// MARK: - Multi-Trip Footprint MapKit Overlay

private struct MultiTripFootprintMapView: UIViewRepresentable {
    let trips: [RecordedTrip]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        return map
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let signature = trips.map { "\($0.id)|\($0.summary.updatedAt ?? $0.summary.endedAt)|\($0.trackPoints.count)" }
        guard context.coordinator.lastTripSignature != signature else { return }
        context.coordinator.lastTripSignature = signature
        mapView.removeOverlays(mapView.overlays)

        var unionRect = MKMapRect.null
        for trip in trips {
            // Split across mid-track (0,0) telemetry gaps so map overview never draws straight-line bridges.
            for seg in TripGeoMath.splitIntoValidCoordinateSegments(trip.trackPoints) {
                guard seg.count >= 2 else { continue }
                let strideStep = max(1, seg.count / 120)
                var coords: [CLLocationCoordinate2D] = []
                for idx in Swift.stride(from: 0, to: seg.count, by: strideStep) {
                    let d = TripGeoMath.toDisplayCoordinate(latitude: seg[idx].latitude, longitude: seg[idx].longitude)
                    coords.append(CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude))
                }
                if let last = seg.last {
                    let d = TripGeoMath.toDisplayCoordinate(latitude: last.latitude, longitude: last.longitude)
                    coords.append(CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude))
                }
                let poly = MKPolyline(coordinates: coords, count: coords.count)
                mapView.addOverlay(poly)
                unionRect = unionRect.isNull ? poly.boundingMapRect : unionRect.union(poly.boundingMapRect)
            }
        }
        if !unionRect.isNull && !unionRect.isEmpty {
            mapView.setVisibleMapRect(unionRect, edgePadding: UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24), animated: false)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var lastTripSignature: [String] = []
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: poly)
                r.strokeColor = UIColor.systemBlue.withAlphaComponent(0.38)
                r.lineWidth = 3.0
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
#endif
