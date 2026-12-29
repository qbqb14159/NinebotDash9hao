// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import Combine
import MapKit
import SwiftUI
import UIKit

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 热力着色模式（车速 / 功率 / 电压 / 压差 / 海拔）
enum TripHeatmapMode: String, CaseIterable, Identifiable {
    case speed
    case power
    case voltage
    case cellDelta
    case altitude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .speed: return "车速"
        case .power: return "功率"
        case .voltage: return "电压"
        case .cellDelta: return "压差"
        case .altitude: return "海拔"
        }
    }
}

private struct TripCursorSource: Equatable, Sendable {
    let points: [TripTrackPoint]
    let segments: [TripSegmentDescriptor]?
    let peak: TripTrackPoint?
}

private struct TripCursorIndex: Sendable {
    let source: TripCursorSource
    let displayPoints: [TripTrackPoint]
    let displayPeak: TripTrackPoint?
    let rawValidCount: Int
    let indices: [Int]
    let geometry: TripHeatmapGeometry
    let chartRows: [RideChartSampleRow]
    let chartMetrics: [RideChartMetricKind]

    init(_ source: TripCursorSource) {
        self.source = source
        let points = RideTrackCorrection.displayPoints(source.points, segments: source.segments)
        displayPoints = points
        displayPeak = source.peak.flatMap { source.points.firstIndex(of: $0) }.map { points[$0] }
        rawValidCount = source.points.lazy.filter(\.hasValidCoordinate).count
        // Keep missing fixes in the time index so a cursor in a dropout cannot snap across it.
        var ordered = points.indices.filter { points[$0].timestamp.isFinite }
        if zip(ordered, ordered.dropFirst()).contains(where: { points[$0.0].timestamp > points[$0.1].timestamp }) {
            ordered.sort { points[$0].timestamp < points[$1].timestamp }
        }
        indices = ordered
        geometry = TripHeatmapGeometry(points: points, segments: source.segments)
        let rows = RideChartDownsampler.buildRows(from: source.points)
        chartRows = rows
        chartMetrics = RideChartMetricKind.allCases.filter { metric in
            rows.contains { $0.values[metric] != nil }
        }
    }

    func nearest(to time: TimeInterval) -> TripTrackPoint? {
        let points = displayPoints
        guard let first = indices.first, let last = indices.last,
              time >= points[first].timestamp, time <= points[last].timestamp else { return nil }
        var low = 0, high = indices.count
        while low < high {
            let mid = (low + high) / 2
            if points[indices[mid]].timestamp < time { low = mid + 1 } else { high = mid }
        }
        let next = points[indices[low]]
        guard next.hasValidCoordinate else { return nil }
        if next.timestamp == time { return next }
        let previous = points[indices[low - 1]]
        guard previous.hasValidCoordinate, indices[low] == indices[low - 1] + 1,
              !geometry.segmentStarts.contains(indices[low]),
              next.timestamp - previous.timestamp <= RideAnalyticsThresholds.default.maxContinuousGapSec else { return nil }
        return time - previous.timestamp <= next.timestamp - time ? previous : next
    }
}

// Keep live dashboard updates out of the archived trip's view tree.
private final class TripDetailUpdates: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private var subscriptions = Set<AnyCancellable>()
    private(set) var reviews: [NavigationArrivalReviewRecord] = []

    init(store: CustomFeatureStore, tripID: String) {
        store.$arrivalReviews.sink { [weak self] records in
            guard let self else { return }
            let matching = records.filter { $0.tripId == tripID }
            guard self.reviews != matching else { return }
            self.objectWillChange.send()
            self.reviews = matching
        }.store(in: &subscriptions)
        observe(store.$manualMarkersRevision)
        observe(store.$privacyZonesRevision)
        observe(store.$hallSpeedMultiplier)
        observe(store.$odometerFollowHallMultiplier)
        observe(store.$odometerIndependentMultiplier)
    }

    private func observe<Value>(_ publisher: Published<Value>.Publisher) {
        publisher.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
    }
}

private struct TripAnalysisKey: Equatable {
    let points: [TripTrackPoint]
    let settings: String
}

private struct TripV3AnalyticsBundle: Sendable {
    let behavior: RideBehaviorAnalysis
    let powerEnergy: RidePowerEnergyReport
    let battery: RideBatteryReport
    let pro: RideProAnalyticsReport
    let dataQuality: RideDataQualityReport
    let timeline: [RideTimelineEvent]
    let odometerCalibration: OdometerCalibrationReport
}

/// 功能 #6（V3 全面升级）：骑行黑匣子单次行程复盘页
/// 支持离线异步分析、5 种热力轨迹 + 游标/事件/分段双向联动、多指标双轴曲线、骑行行为/能耗电费/电池/分段/进阶分析/时间轴/数据质量/标签快照、离线回放与脱敏海报。
struct TripDetailView: View {
    let trip: RecordedTrip
    let customStore: CustomFeatureStore
    @StateObject private var updates: TripDetailUpdates
    @ObservedObject private var extStore = RideV3ExtensionStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var currentTrip: RecordedTrip
    @State private var analyzedTrip: RecordedTrip
    @State private var noteDraft: String
    @State private var isSavingNote = false
    @State private var noteSavedFeedback = false

    private let cellDeltaPeak: TripCellDeltaPeak?
    @State private var heatmapMode: TripHeatmapMode
    @State private var splitPreset: RideSplitLengthPreset = .km1
    @State private var selectedTimestamp: TimeInterval?
    @State private var highlightRange: ClosedRange<TimeInterval>?

    @State private var cursorIndex: TripCursorIndex?
    @State private var splitReport: RideSplitReport?
    @State private var analytics: TripV3AnalyticsBundle?
    @State private var isAnalyzing = true

    @State private var showPlaybackSheet = false
    @State private var showPosterSheet = false
    @State private var showSplitSheet = false
    @State private var pendingSplitTimestamp: TimeInterval? = nil
    @State private var showSaveRouteAlert = false
    @State private var routeNameDraft = ""

    @State private var vehicleDraft = ""
    @State private var batteryDraft = ""
    @State private var modTagDraft = ""
    @State private var customTagDraft = ""

    @State private var expandBehavior = true
    @State private var expandPowerEnergy = true
    @State private var expandBattery = true
    @State private var expandSplits = true
    @State private var expandPro = false
    @State private var expandTimeline = false
    @State private var expandQuality = false
    @State private var expandOdometerCalibration = true
    @State private var expandTagsSnapshot = false
    @State private var expandRangeAnalysis = false
    @State private var manualMarkers: [TripManualMarker] = []
    @State private var pendingSuggestedOdoMultiplier: Double? = nil

    @State private var shareItem: CustomShareableURL?
    @State private var exportErrorMessage: String?
    @State private var maskShareExportStartEnd: Bool = true
    @State private var showPrivacyZonesSheet: Bool = false
    @State private var confirmDelete = false

    init(trip: RecordedTrip, customStore: CustomFeatureStore, cellDeltaPeak: TripCellDeltaPeak? = nil) {
        self.trip = trip
        self.customStore = customStore
        self.cellDeltaPeak = cellDeltaPeak
        _heatmapMode = State(initialValue: cellDeltaPeak == nil ? .speed : .cellDelta)
        _selectedTimestamp = State(initialValue: cellDeltaPeak?.sample?.timestamp)
        _updates = StateObject(wrappedValue: TripDetailUpdates(store: customStore, tripID: trip.id))
        _currentTrip = State(initialValue: trip)
        _analyzedTrip = State(initialValue: customStore.historyTrips.first { $0.id == trip.id } ?? trip)
        _noteDraft = State(initialValue: trip.summary.note ?? "")
    }

    private var summary: CustomTripArchiveSummary { analyzedTrip.summary }
    private var cursorSource: TripCursorSource {
        TripCursorSource(points: currentTrip.trackPoints, segments: currentTrip.segments, peak: cellDeltaPeak?.sample)
    }
    private var validPointCount: Int { cursorIndex?.geometry.validPointCount ?? 0 }

    private var isPeakSelected: Bool {
        guard let sample = cellDeltaPeak?.sample else { return false }
        return selectedTimestamp == sample.timestamp
    }

    private var selectedCoordinate: CLLocationCoordinate2D? {
        guard let ts = selectedTimestamp, let index = cursorIndex,
              let pt = isPeakSelected ? index.displayPeak : index.nearest(to: ts),
              pt.hasValidCoordinate else { return nil }
        return CLLocationCoordinate2D(latitude: pt.latitude, longitude: pt.longitude)
    }

    private var tripMeta: RideTripSidecarMetadata {
        extStore.metadata(for: currentTrip.id)
    }

    private var powerSettingsKey: String {
        "\(currentTrip.id)-\(extStore.electricityPricePerKwh)-\(extStore.chargingEfficiency)-\(extStore.electricityCostEnabled)"
    }

    private var splitTaskKey: TripAnalysisKey {
        TripAnalysisKey(points: currentTrip.trackPoints, settings: "\(powerSettingsKey)-\(splitPreset.rawValue)")
    }

    private var analyticsTaskKey: TripAnalysisKey {
        let meta = tripMeta
        let settings = "\(powerSettingsKey)-\(customStore.effectiveOdometerMultiplier)-\(customStore.manualMarkersRevision)-\(meta.batteryDeviceUUID ?? "")-\(meta.batterySnapshotLabel ?? "")-\(meta.batteryCapacityAh ?? -1)-\(meta.batteryNominalVoltageV ?? -1)-\(meta.batteryNominalWh ?? -1)-\(meta.odometerSnapshot?.rawVehicleOdoKm ?? -1)-\(meta.odometerSnapshot?.appliedMultiplier ?? -1)"
        return TripAnalysisKey(points: currentTrip.trackPoints, settings: settings)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                quickActionBar
                heatmapCard
                coreRideStatsCard
                interactiveChartCard
                TripRangeAnalysisView(
                    trip: currentTrip,
                    manualMarkers: manualMarkers,
                    selectedTimestamp: $selectedTimestamp,
                    highlightRange: $highlightRange,
                    isExpanded: $expandRangeAnalysis
                )
                TripDetailManualMarkersCard(
                    trip: currentTrip,
                    markers: manualMarkers,
                    selectedTimestamp: $selectedTimestamp,
                    onMarkersChanged: {
                        manualMarkers = TripManualMarkerStore.shared.markers(forTripId: currentTrip.id)
                        customStore.bumpManualMarkersRevision()
                    },
                    onApplyRangeFromMarkers: { range in
                        highlightRange = range
                        selectedTimestamp = range.lowerBound
                        withAnimation(.easeInOut(duration: 0.2)) {
                            expandRangeAnalysis = true
                        }
                    }
                )

                if let bundle = analytics {
                    TripArrivalReviewCardView(
                        reviews: updates.reviews
                    )
                    odometerCalibrationSection(bundle.odometerCalibration)
                    behaviorSection(bundle.behavior)
                    powerEnergySection(bundle.powerEnergy)
                    batterySection(bundle.battery)
                    splitsSection(splitReport)
                    proSection(bundle.pro)
                    timelineSection(bundle.timeline)
                    dataQualitySection(bundle.dataQuality)
                } else if isAnalyzing {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在离线计算 V3 深度分析…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(16)
                    .customNativeCard()
                }

                tagsAndSnapshotSection
                noteEditorCard
                exportActionCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("行程复盘")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    pendingSplitTimestamp = nil
                    showSplitSheet = true
                } label: {
                    Image(systemName: "scissors")
                }
                .disabled(currentTrip.trackPoints.count < 2)
                Button {
                    showPosterSheet = true
                } label: {
                    Image(systemName: "photo.on.rectangle.angled")
                }
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red)
                }
            }
        }
        .task(id: cursorSource) {
            let source = cursorSource
            guard cursorIndex?.source != source else { return }
            let index = await Task.detached(priority: .userInitiated) { TripCursorIndex(source) }.value
            guard !Task.isCancelled, source == cursorSource else { return }
            cursorIndex = index
        }
        .task(id: splitTaskKey) {
            let key = splitTaskKey
            let target = currentTrip
            let config = RideSplitConfig(splitLengthKm: splitPreset.rawValue, powerEnergyConfig: extStore.powerEnergyConfig())
            splitReport = nil
            let report = await Task.detached(priority: .userInitiated) {
                RideSplitAnalyzer.analyze(trip: target, config: config)
            }.value
            guard !Task.isCancelled, key == splitTaskKey else { return }
            splitReport = report
        }
        .task(id: analyticsTaskKey) {
            await runOffMainThreadAnalytics()
        }
        .onAppear {
            let meta = extStore.metadata(for: currentTrip.id)
            vehicleDraft = meta.vehicleSnapshotName ?? ""
            batteryDraft = meta.batterySnapshotLabel ?? ""
            modTagDraft = meta.modTag ?? ""
            manualMarkers = TripManualMarkerStore.shared.markers(forTripId: currentTrip.id)
        }
        .onChange(of: customStore.manualMarkersRevision) { _ in
            manualMarkers = TripManualMarkerStore.shared.markers(forTripId: currentTrip.id)
        }
        .sheet(isPresented: $showPlaybackSheet) {
            TripPlaybackView(
                trip: currentTrip,
                timelineEvents: analytics?.timeline ?? [],
                onRequestSplitAtTimestamp: { ts in
                    pendingSplitTimestamp = ts
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showSplitSheet = true
                    }
                }
            )
        }
        .sheet(isPresented: $showSplitSheet) {
            TripSplitEditorSheet(
                trip: currentTrip,
                customStore: customStore,
                extStore: extStore,
                initialSplitTimestamp: pendingSplitTimestamp,
                onSplitCompleted: { _, _ in
                    dismiss()
                }
            )
        }
        .sheet(isPresented: $showPosterSheet) {
            TripSharePosterView(trip: analyzedTrip, metadata: tripMeta, customStore: customStore)
        }
        .sheet(item: $shareItem) { item in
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
        .alert("设为常用路线", isPresented: $showSaveRouteAlert) {
            TextField("路线名称（如：早高峰通勤）", text: $routeNameDraft)
            Button("保存") {
                extStore.addManualRoute(name: routeNameDraft, representativeTripId: currentTrip.id)
                routeNameDraft = ""
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将本趟轨迹设为常用路线基准，系统会自动聚合匹配所有同路线历史记录。")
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

    // MARK: - Off-Main-Thread Analytics Runner

    @MainActor
    private func runOffMainThreadAnalytics() async {
        let key = analyticsTaskKey
        isAnalyzing = true
        let targetTrip = analyzedTrip
        let powerCfg = extStore.powerEnergyConfig()
        // V3-03 Rev 2: Strictly use this trip's own historical bound battery snapshot (never fall back to current battery config).
        let meta = extStore.metadata(for: targetTrip.id)
        let histCap = RideBatterySnapshotResolver.resolvedHistoricalCapacity(for: meta)
        let batCfg = RideBatteryConfig(confirmedCapacityAh: histCap?.capacityAh)
        let nominalPackWh: Double? = histCap?.nominalWh
        let odoSnap = meta.odometerSnapshot
        let currentOdoMult = customStore.effectiveOdometerMultiplier
        let tripMarkers = TripManualMarkerStore.shared.markers(forTripId: targetTrip.id)

        let bundle = await Task.detached(priority: .userInitiated) { () -> TripV3AnalyticsBundle in
            let beh = RideBehaviorAnalyzer.analyze(trip: targetTrip)
            let pwr = RidePowerEnergyAnalyzer.analyze(trip: targetTrip, config: powerCfg)
            let bat = RideBatteryAnalyzer.analyze(trip: targetTrip, config: batCfg)
            let pro = RideProAnalyzer.analyze(trip: targetTrip, nominalPackWh: nominalPackWh)
            let dq = RideDataQualityAnalyzer.analyze(trip: targetTrip, powerReport: pwr, batteryReport: bat)
            let baseTl = RideEventTimelineBuilder.build(trip: targetTrip, behavior: beh, power: pwr, battery: bat, pro: pro)
            let tl = RideEventTimelineBuilder.mergeManualMarkers(
                events: baseTl,
                markers: tripMarkers,
                tripStartTimestamp: targetTrip.trackPoints.first?.timestamp ?? targetTrip.summary.startedAt
            )
            let odo = OdometerCalibrationAnalyzer.analyze(
                trip: targetTrip,
                snapshot: odoSnap,
                currentEffectiveMultiplier: currentOdoMult
            )
            return TripV3AnalyticsBundle(
                behavior: beh, powerEnergy: pwr, battery: bat, pro: pro, dataQuality: dq, timeline: tl, odometerCalibration: odo
            )
        }.value

        guard !Task.isCancelled, key == analyticsTaskKey else { return }
        self.analytics = bundle
        self.isAnalyzing = false
    }

    // MARK: - DIST-01: Odometer Calibration & GPS Cross-Check

    private func odometerCalibrationSection(_ r: OdometerCalibrationReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandOdometerCalibration.toggle()
                }
            } label: {
                HStack {
                    CustomCardHeader(
                        title: "仪表里程校准与 GPS 对照",
                        systemImage: "ruler.fill",
                        trailingText: r.credibility.displayLabel,
                        tint: .teal
                    )
                    Image(systemName: expandOdometerCalibration ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if expandOdometerCalibration {
                if !r.isAvailable {
                    Text(r.unavailableReason?.displayText ?? "原车仪表里程对照不可用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        odoMetricTile(r.rawDeltaVsGpsKm != nil ? "原车仪表里程" : "原车仪表有效累计", r.rawVehicleOdoKm.map { String(format: "%.2f km", $0) } ?? "--")
                        odoMetricTile("里程校准倍率", r.appliedMultiplier.map { String(format: "%.3f×", $0) } ?? "--")
                        odoMetricTile(r.rawDeltaVsGpsKm != nil ? "校准后仪表里程" : "校准后有效累计", r.calibratedVehicleOdoKm.map { String(format: "%.2f km", $0) } ?? "--")
                        odoMetricTile("GPS 有效轨迹里程", String(format: "%.2f km", r.independentGpsKm))
                        odoMetricTile("当前骑行统计里程", String(format: "%.2f km", r.recordedSummaryKm))
                        odoMetricTile("GPS / 同步时长占比", String(format: "%.1f%% / %.1f%%", r.gpsCoverageRatio * 100.0, r.pairedCoverageRatio * 100.0))
                    }
                    Text("前者是过滤漂移后 GPS 有效的时间占比，后者是仪表与 GPS 同时有效的时间占比。偏差为仪表里程减去 GPS 里程。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if let rawDk = r.rawDeltaVsGpsKm, let rawDp = r.rawDeltaVsGpsPercent,
                       let calDk = r.calibratedDeltaVsGpsKm, let calDp = r.calibratedDeltaVsGpsPercent {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(format: "全程校准前 vs GPS：%@%.2f km (%@%.1f%%)", rawDk >= 0 ? "+" : "", rawDk, rawDp >= 0 ? "+" : "", rawDp))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(String(format: "全程校准后 vs GPS：%@%.2f km (%@%.1f%%)", calDk >= 0 ? "+" : "", calDk, calDp >= 0 ? "+" : "", calDp))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(abs(calDp) <= 3.0 ? Color.green : Color.orange)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if let pRawDk = r.pairedRawDeltaVsGpsKm, let pRawDp = r.pairedRawDeltaVsGpsPercent,
                              let pCalDk = r.pairedCalibratedDeltaVsGpsKm, let pCalDp = r.pairedCalibratedDeltaVsGpsPercent,
                              let pOdo = r.pairedValidOdoKm, let pGps = r.pairedValidGpsKm {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(format: "同步路段：原车仪表 %.2f km，GPS %.2f km", pOdo, pGps))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(String(format: "同区间校准前：%@%.2f km (%@%.1f%%)", pRawDk >= 0 ? "+" : "", pRawDk, pRawDp >= 0 ? "+" : "", pRawDp))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(String(format: "同区间校准后：%@%.2f km (%@%.1f%%)", pCalDk >= 0 ? "+" : "", pCalDk, pCalDp >= 0 ? "+" : "", pCalDp))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(abs(pCalDp) <= 3.0 ? Color.green : Color.orange)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    if let suggested = r.suggestedMultiplier {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(format: "建议里程倍率：%.3f×", suggested))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                Text("按同步路段的 GPS 里程 ÷ 原车仪表里程计算，确认后生效")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("应用倍率") {
                                pendingSuggestedOdoMultiplier = suggested
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(Color.teal.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else if let skip = r.suggestionSkipReason {
                        Text(skip)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(r.notes, id: \.self) { note in
                        Text("• \(note)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .customNativeCard()
        .alert(
            "确认应用建议里程倍率",
            isPresented: Binding(
                get: { pendingSuggestedOdoMultiplier != nil },
                set: { if !$0 { pendingSuggestedOdoMultiplier = nil } }
            )
        ) {
            if let s = pendingSuggestedOdoMultiplier {
                Button(String(format: "设为独立倍率 %.3f×", s)) {
                    customStore.applySuggestedOdometerMultiplier(s)
                    pendingSuggestedOdoMultiplier = nil
                }
            }
            Button("取消", role: .cancel) {
                pendingSuggestedOdoMultiplier = nil
            }
        } message: {
            if let s = pendingSuggestedOdoMultiplier {
                Text(String(format: "将仪表里程倍率单独设为 %.3f×，用于后续行程的 GPS 对照。历史记录和骑行统计里程保持原值。", s))
            }
        }
    }

    private func odoMetricTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Quick Actions (Playback / Poster / Manual Route)

    private var quickActionBar: some View {
        HStack(spacing: 8) {
            Button {
                showPlaybackSheet = true
            } label: {
                Label("离线回放", systemImage: "play.circle.fill")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .disabled(currentTrip.trackPoints.count < 2)

            Button {
                showPosterSheet = true
            } label: {
                Label("分享海报", systemImage: "sparkles.rectangle.stack")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.bordered)

            Button {
                routeNameDraft = tripMeta.tags.first.map { "\($0)路线" } ?? "常用路线"
                showSaveRouteAlert = true
            } label: {
                Label("设为常用", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.bordered)
            .disabled((cursorIndex?.rawValidCount ?? 0) < 4)
        }
    }

    // MARK: - 1. 热力着色轨迹图（5 模式 + 游标/事件/分段联动）

    private var heatmapCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "热力轨迹复盘",
                systemImage: "map.fill",
                trailingText: analytics.map { "\($0.dataQuality.grade.label) · \(validPointCount) 点" } ?? "\(validPointCount) 点",
                tint: .blue
            )

            if let peak = cellDeltaPeak {
                VStack(alignment: .leading, spacing: 3) {
                    Label("\(peak.category) · 全程峰值 \(peak.millivolts) mV", systemImage: "scope")
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(.indigo)
                    let displayPeak = TripCellDeltaPeak(event: peak.event, millivolts: peak.millivolts, sample: cursorIndex?.displayPeak)
                    Text(cursorIndex == nil ? peak.details : displayPeak.details).font(.caption).foregroundStyle(.secondary)
                    if let sample = peak.sample, !isPeakSelected || heatmapMode != .cellDelta {
                        Button("返回压差峰值") {
                            selectedTimestamp = sample.timestamp
                            highlightRange = nil
                            heatmapMode = .cellDelta
                        }
                        .font(.caption)
                    }
                }
            }

            Picker("着色模式", selection: $heatmapMode) {
                ForEach(TripHeatmapMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if cursorIndex?.source != cursorSource {
                ProgressView("正在整理轨迹…")
            } else if let index = cursorIndex, validPointCount >= 2 || index.displayPeak?.hasValidCoordinate == true {
                TripHeatmapMapView(
                    index: index,
                    mode: heatmapMode,
                    maxSpeedKmh: max(20.0, summary.maxSpeedKmh),
                    peakPowerWatts: max(1200.0, summary.peakPowerWatts),
                    cursorCoordinate: selectedCoordinate,
                    focusPeak: isPeakSelected,
                    highlightRange: highlightRange,
                    stopEvents: analytics?.behavior.stopEvents ?? [],
                    manualMarkers: manualMarkers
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
                .padding(.vertical, 30)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var heatmapLegendBar: some View {
        let (leftText, rightText, colors): (String, String, [Color]) = {
            switch heatmapMode {
            case .speed:
                return ("0 km/h", String(format: "%.0f km/h", max(20.0, summary.maxSpeedKmh)), [.blue, .cyan, .green, .yellow, .orange, .red])
            case .power:
                return ("回充", String(format: "%.0f W", max(1200.0, summary.peakPowerWatts)), [.green, .cyan, .blue, .orange, .red])
            case .voltage:
                let lo = analytics?.battery.voltage.minVoltageV.map { String(format: "%.1fV", $0) } ?? "低压"
                let hi = analytics?.battery.voltage.maxVoltageV.map { String(format: "%.1fV", $0) } ?? "高压"
                return (lo, hi, [.red, .orange, .yellow, .green, .blue])
            case .cellDelta:
                let hi = analytics?.battery.cellDelta.maxCellDeltaMv.map { "\($0) mV" } ?? "高压差"
                return ("0 mV", hi, [.green, .yellow, .orange, .red])
            case .altitude:
                return ("低海拔", "高海拔", [.teal, .green, .yellow, .orange])
            }
        }()

        return HStack(spacing: 8) {
            Text(leftText).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                .frame(height: 7)
                .clipShape(Capsule())
            Text(rightText).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    // MARK: - 2. 核心骑行统计

    private var coreRideStatsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "行程概览",
                systemImage: "speedometer",
                trailingText: TripHistoryView.formatDateHeader(summary.startedAt),
                tint: .blue
            )

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                statCell(title: "校准总里程", value: String(format: "%.2f km", summary.distanceKm))
                statCell(title: "骑行总时长", value: TripHistoryView.formatDuration(summary.durationSec))
                statCell(title: "平均 / 最高车速", value: String(format: "%.1f / %.1f km/h", summary.avgSpeedKmh, summary.maxSpeedKmh))
                statCell(title: "平均能耗", value: summary.avgWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--")
                if let s = summary.startSocPercent, let e = summary.endSocPercent {
                    statCell(title: "起止电量 (SOC)", value: "\(s)% → \(e)%")
                }
                if summary.elevationGainMeters != nil || summary.elevationLossMeters != nil {
                    let g = summary.elevationGainMeters.map { String(format: "+%.0fm", $0) } ?? "--"
                    let l = summary.elevationLossMeters.map { String(format: "-%.0fm", $0) } ?? "--"
                    statCell(title: "累计爬升 / 下降", value: "\(g) / \(l)")
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 3. 多指标双轴交互曲线

    private var interactiveChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "多指标遥测曲线",
                systemImage: "waveform.path.ecg",
                trailingText: "拖动联动地图",
                tint: .indigo
            )
            if let index = cursorIndex, index.source == cursorSource {
                TripAnalyticsChartsView(
                    rows: index.chartRows,
                    availableMetrics: index.chartMetrics,
                    selectedTimestamp: $selectedTimestamp,
                    highlightRange: $highlightRange
                )
            } else {
                ProgressView("正在整理曲线…")
                    .frame(maxWidth: .infinity, minHeight: 190)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 4. 骑行行为与停车分析 (Phase 1A)

    private func behaviorSection(_ beh: RideBehaviorAnalysis) -> some View {
        collapsibleCard(
            title: "骑行行为与速度分布",
            icon: "figure.outdoor.cycle",
            trailing: String(format: "%d 次停车 · 有效时长 %.0f%%", beh.stopCount, beh.dataCoverageRatio * 100),
            tint: .teal,
            isExpanded: $expandBehavior
        ) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                statCell(title: "移动 / 停车 / 未知", value: "\(TripHistoryView.formatDuration(beh.effectiveMovingDurationSec)) / \(TripHistoryView.formatDuration(beh.effectiveStoppedDurationSec)) / \(TripHistoryView.formatDuration(beh.unknownDurationSec))")
                statCell(title: "移动占比", value: beh.movingRatio.map { String(format: "%.0f%%", $0 * 100) } ?? "--")
                statCell(title: "速度 P50 / P85 / P95", value: formatSpeedPercentiles(beh))
                statCell(title: "最长连续骑行", value: String(format: "%.2f km · %@", beh.longestContinuousRideDistanceKm, TripHistoryView.formatDuration(beh.longestContinuousRideDurationSec)))
                statCell(title: "确认停车 / 均停", value: "\(beh.stopCount) 次 · \(beh.averageStopDurationSec.map { String(format: "%.0fs", $0) } ?? "--")")
                statCell(title: "每公里停车", value: beh.stopsPerKm.map { String(format: "%.1f 次/km", $0) } ?? "--")
            }

            let activeZones = beh.speedZones.filter { $0.durationSec > 0.5 }
            if !activeZones.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("速度区间分布").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(activeZones, id: \.zone) { z in
                        HStack(spacing: 8) {
                            Text(speedZoneLabel(z.zone))
                                .font(.caption2.monospacedDigit())
                                .frame(width: 64, alignment: .leading)
                            GeometryReader { geo in
                                Capsule()
                                    .fill(Color.teal.opacity(0.75))
                                    .frame(width: max(4, geo.size.width * CGFloat(z.timeRatio)))
                            }
                            .frame(height: 8)
                            Text(String(format: "%.0f%%", z.timeRatio * 100))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. 功率、能耗与电费分析 (Phase 1B)

    private func powerEnergySection(_ pe: RidePowerEnergyReport) -> some View {
        collapsibleCard(
            title: "功率、能耗与电费",
            icon: "bolt.fill",
            trailing: pe.electricityCost.gridSideCost.map { String(format: "约 ¥%.2f", $0) } ?? nil,
            tint: .orange,
            isExpanded: $expandPowerEnergy
        ) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                statCell(title: "平均放电 / 净功率", value: "\(pe.power.avgDischargePowerWatts.map { "\(Int($0.rounded()))W" } ?? "--") / \(pe.power.avgNetPowerWatts.map { "\(Int($0.rounded()))W" } ?? "--")")
                statCell(title: "峰值输出 / 回充", value: "\(pe.power.peakDischargePowerWatts.map { "\(Int($0.rounded()))W" } ?? "--") / \(pe.power.peakRegenPowerWatts.map { "\(Int($0.rounded()))W" } ?? "--")")
                statCell(title: "百公里电耗 / Ah/km", value: "\(pe.energy.kwhPer100Km.map { String(format: "%.2f kWh", $0) } ?? "--") · \(pe.energy.ahPerKm.map { String(format: "%.2f", $0) } ?? "--")")
                statCell(title: "回收率 / 等效续航", value: "\(pe.energy.regenRatio.map { String(format: "%.1f%%", $0 * 100) } ?? "--") · \(pe.energy.regenEquivalentDistanceKm.map { String(format: "+%.2fkm", $0) } ?? "--")")
                statCell(title: "高功率 (>2kW) 时长", value: "\(TripHistoryView.formatDuration(pe.power.highPowerDurationSec)) (\(pe.power.highPowerRatio.map { String(format: "%.0f%%", $0 * 100) } ?? "--"))")
                if pe.electricityCost.enabled {
                    statCell(
                        title: "电费估算（电池 / 电网）",
                        value: "\(pe.electricityCost.batterySideCost.map { String(format: "¥%.2f", $0) } ?? "--") / \(pe.electricityCost.gridSideCost.map { String(format: "¥%.2f", $0) } ?? "--")"
                    )
                }
            }

            let peaks = pe.power.sustainedPeaks.filter { $0.averageWatts != nil }
            if !peaks.isEmpty {
                HStack(spacing: 6) {
                    ForEach(peaks, id: \.windowSec) { pk in
                        Button {
                            if let s = pk.startTimestamp, let e = pk.endTimestamp {
                                highlightRange = s...e
                                selectedTimestamp = s
                            }
                        } label: {
                            VStack(spacing: 2) {
                                Text("\(Int(pk.windowSec))s 峰值").font(.system(size: 9)).foregroundStyle(.secondary)
                                Text("\(Int((pk.averageWatts ?? 0).rounded()))W").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(.orange)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - 6. 电池状态分析 (Phase 1C-2)

    private func batterySection(_ bat: RideBatteryReport) -> some View {
        collapsibleCard(
            title: "电池与电芯状态",
            icon: "battery.75percent",
            trailing: bat.cellDelta.maxCellDeltaMv.map { "最大压差 \($0) mV" } ?? nil,
            tint: .green,
            isExpanded: $expandBattery
        ) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                statCell(
                    title: "电压 最小 / 最大 / 均值",
                    value: "\(bat.voltage.minVoltageV.map { String(format: "%.1f", $0) } ?? "--") / \(bat.voltage.maxVoltageV.map { String(format: "%.1f", $0) } ?? "--") / \(bat.voltage.avgVoltageV.map { String(format: "%.1fV", $0) } ?? "--")"
                )
                statCell(
                    title: "起止压降 / 跨度",
                    value: "\(bat.voltage.voltageDropV.map { String(format: "%.1fV", $0) } ?? "--") / \(bat.voltage.voltageSpanV.map { String(format: "%.1fV", $0) } ?? "--")"
                )
                statCell(
                    title: "电芯压差 均值 / P95 / 峰",
                    value: "\(bat.cellDelta.avgCellDeltaMv.map { String(format: "%.0f", $0) } ?? "--") / \(bat.cellDelta.p95CellDeltaMv.map { String(format: "%.0f", $0) } ?? "--") / \(bat.cellDelta.maxCellDeltaMv.map { "\($0)mV" } ?? "--")"
                )
                statCell(
                    title: "放电倍率 均值 / 峰值",
                    value: bat.cRate.peakDischargeCRate != nil
                        ? "\(bat.cRate.avgDischargeCRate.map { String(format: "%.2fC", $0) } ?? "--") / \(bat.cRate.peakDischargeCRate.map { String(format: "%.2fC", $0) } ?? "--")"
                        : (bat.cRate.peakUnavailableReason == .noConfirmedCapacity ? "需确认电池容量" : "--")
                )
            }
        }
    }

    // MARK: - 7. 里程分段表 (Phase 1C-1)

    private func splitsSection(_ splits: RideSplitReport?) -> some View {
        collapsibleCard(
            title: "里程分段分析",
            icon: "ruler.fill",
            trailing: splits.map { "\($0.segments.count) 段" } ?? "计算中",
            tint: .blue,
            isExpanded: $expandSplits
        ) {
            Picker("分段步长", selection: $splitPreset) {
                Text("0.5 km").tag(RideSplitLengthPreset.m500)
                Text("1 km").tag(RideSplitLengthPreset.km1)
                Text("2 km").tag(RideSplitLengthPreset.km2)
                Text("5 km").tag(RideSplitLengthPreset.km5)
            }
            .pickerStyle(.segmented)

            if splits == nil {
                ProgressView()
            } else if let splits, !splits.segments.isEmpty {
                ForEach(splits.segments, id: \.index) { seg in
                    let isSelected = highlightRange == (seg.startTimestamp...seg.endTimestamp)
                    Button {
                        if isSelected {
                            highlightRange = nil
                        } else {
                            highlightRange = seg.startTimestamp...seg.endTimestamp
                            selectedTimestamp = seg.startTimestamp
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text("#\(seg.index)\(seg.isPartialTail ? "*" : "")")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .frame(width: 28, alignment: .leading)
                            Text(String(format: "%.2fkm", seg.actualDistanceKm))
                                .font(.caption2.monospacedDigit())
                                .frame(width: 48, alignment: .leading)
                            Text(seg.avgSpeedKmh.map { String(format: "%.1fkm/h", $0) } ?? "--")
                                .font(.caption2.monospacedDigit())
                                .frame(width: 60, alignment: .leading)
                            Spacer()
                            Text(seg.whPerKm.map { String(format: "%.0f Wh/km", $0) } ?? "--")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.orange)
                            if let gain = seg.elevationGainMeters, gain > 0 {
                                Text(String(format: "+%.0fm", gain))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.teal)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            isSelected ? Color.blue.opacity(0.16) : Color(uiColor: .tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("暂无有效分段数据。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 8. 进阶专业分析 (Phase 5)

    private func proSection(_ pro: RideProAnalyticsReport) -> some View {
        collapsibleCard(
            title: "进阶分析（加速 / 巡航 / 压降内阻）",
            icon: "gauge.with.dots.needle.67percent",
            trailing: "\(pro.harshEvents.count) 次急加/急刹",
            tint: .purple,
            isExpanded: $expandPro
        ) {
            // Acceleration splits
            VStack(alignment: .leading, spacing: 6) {
                Text("自然加速分段（仅高频连续段）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(pro.accelerationSplits) { sp in
                        statCell(
                            title: "\(sp.id) km/h",
                            value: sp.bestTimeSec.map { String(format: "%.2f s", $0) } ?? "样本不足"
                        )
                    }
                }
            }

            // Cruise & Range forecast
            VStack(alignment: .leading, spacing: 6) {
                Text("稳态巡航与续航估算").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    statCell(title: "稳态巡航能耗", value: pro.cruiseRange.stableCruiseWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--")
                    statCell(title: "每 1% SOC 里程", value: pro.cruiseRange.kmPerOnePercentSoc.map { String(format: "%.2f km", $0) } ?? "--")
                    statCell(title: "满电估算续航", value: pro.cruiseRange.fullChargeRangeEstimateKm.map { String(format: "%.0f km", $0) } ?? "--")
                    statCell(
                        title: "估算内阻 / 最大压降",
                        value: pro.internalResistance.estimatedResistanceMilliOhm.map { String(format: "%.0f mΩ · %.1fV", $0, pro.internalResistance.maxTransientSagV ?? 0) } ?? "样本不足"
                    )
                }
                Text(pro.cruiseRange.limitationsNote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(pro.internalResistance.disclaimer)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 9. 行程事件时间轴 (Phase 7)

    private func timelineSection(_ events: [RideTimelineEvent]) -> some View {
        collapsibleCard(
            title: "行程事件时间轴",
            icon: "list.bullet.indent",
            trailing: "\(events.count) 项",
            tint: .indigo,
            isExpanded: $expandTimeline
        ) {
            ForEach(events) { ev in
                Button {
                    selectedTimestamp = ev.timestamp
                    highlightRange = nil
                } label: {
                    HStack(spacing: 10) {
                        Text(TripHistoryView.formatDuration(ev.elapsedSec))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .leading)
                        Text(ev.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(ev.detail)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 10. 数据质量诊断 (Phase 7)

    private func dataQualitySection(_ dq: RideDataQualityReport) -> some View {
        collapsibleCard(
            title: "数据采集完整性",
            icon: "checkmark.shield.fill",
            trailing: dq.grade.label,
            tint: dq.grade == .a ? .green : (dq.grade == .b ? .blue : .orange),
            isExpanded: $expandQuality
        ) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                statCell(title: "有坐标的采样点", value: String(format: "%.0f%%", dq.validGpsRatio * 100))
                statCell(title: "功率记录覆盖率", value: String(format: "%.0f%%", dq.powerCoverageRatio * 100))
                statCell(title: "电压 / 压差覆盖", value: String(format: "%.0f%% / %.0f%%", dq.voltageCoverageRatio * 100, dq.cellDeltaCoverageRatio * 100))
                statCell(title: "采样间隔超过 5 秒", value: dq.medianIntervalSec == nil ? "--" : "\(dq.telemetryGapCount) 次")
                statCell(title: "采样间隔中位数", value: dq.medianIntervalSec.map { String(format: "%.2f 秒", $0) } ?? "--")
                statCell(title: "95% 的间隔不超过", value: dq.p95IntervalSec.map { String(format: "%.2f 秒", $0) } ?? "--")
            }
            if dq.grade == .a {
                Text("A级：综合覆盖得分至少 88%，超过 5 秒的采样间隔最多 2 次。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(dq.notes, id: \.self) { note in
                Text("• \(note)").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 11. 标签与车辆/改装快照 (Sidecar)

    private var tagsAndSnapshotSection: some View {
        collapsibleCard(
            title: "标签与车辆配置快照",
            icon: "tag.fill",
            trailing: tripMeta.tags.isEmpty ? nil : tripMeta.tags.joined(separator: "·"),
            tint: .pink,
            isExpanded: $expandTagsSnapshot
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(extStore.allKnownTags, id: \.self) { tag in
                        let selected = tripMeta.tags.contains(tag)
                        Button {
                            extStore.toggleTag(tag, for: currentTrip.id)
                        } label: {
                            Text("#\(tag)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selected ? Color.pink : Color.secondary.opacity(0.14), in: Capsule())
                                .foregroundStyle(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("自定义标签", text: $customTagDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("添加") {
                    extStore.toggleTag(customTagDraft, for: currentTrip.id)
                    customTagDraft = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(spacing: 8) {
                TextField("车辆快照（如：九号 M95c）", text: $vehicleDraft).textFieldStyle(.roundedBorder).font(.caption)
                TextField("电池快照（如：72V50Ah 磷酸铁锂）", text: $batteryDraft).textFieldStyle(.roundedBorder).font(.caption)
                TextField("改装对照标签（如：半热熔胎 / 原厂控）", text: $modTagDraft).textFieldStyle(.roundedBorder).font(.caption)
                HStack {
                    Spacer()
                    Button("保存快照") {
                        extStore.updateMetadata(for: currentTrip.id) { meta in
                            meta.vehicleSnapshotName = vehicleDraft.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                            meta.batterySnapshotLabel = batteryDraft.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                            meta.modTag = modTagDraft.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - 12. 行程备注编辑 & 导出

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
                        ProgressView().controlSize(.small)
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

    private var exportActionCard: some View {
        let _ = customStore.privacyZonesRevision
        let storageHealthy = PrivacyZoneStore.shared.storageState.isHealthy
        let enabledZoneCount = PrivacyZoneStore.shared.enabledZones().count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                CustomCardHeader(title: "脱敏分享与完整备份", systemImage: "square.and.arrow.up", tint: .indigo)
                Spacer()
                Button("隐私区域") {
                    showPrivacyZonesSheet = true
                }
                .font(.caption.weight(.semibold))
            }

            Toggle("GPX / CSV 分享隐藏起终点 300m", isOn: $maskShareExportStartEnd)
                .font(.caption)

            if !storageHealthy {
                Label("无法读取隐私区域。为避免暴露原始轨迹，已暂停 GPX 和 CSV 脱敏分享。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
            } else {
                Text("脱敏分享（GPX / CSV）将自动应用\(maskShareExportStartEnd ? "起终点 300m + " : "")\(enabledZoneCount) 个已启用隐私区域；完整备份（JSON）保留原始数据用于迁移恢复。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button { exportTrip(format: .gpx) } label: {
                    Label("脱敏 GPX", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                }.buttonStyle(.borderedProminent)

                Button { exportTrip(format: .csv) } label: {
                    Label("脱敏 CSV", systemImage: "tablecells")
                        .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                }.buttonStyle(.bordered)

                Button { exportTrip(format: .json) } label: {
                    Label("完整备份", systemImage: "archivebox")
                        .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                }.buttonStyle(.bordered)
            }
            .disabled(isPreparingExport)
            if isPreparingExport { ProgressView("正在准备导出…") }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Helpers

    @State private var isPreparingExport = false
    private enum ExportFormat: Sendable { case gpx, csv, json }

    private func exportTrip(format: ExportFormat) {
        guard !isPreparingExport, shareItem == nil else { return }
        isPreparingExport = true
        let trip = currentTrip
        let mask = maskShareExportStartEnd
        Task { @MainActor in
            defer { isPreparingExport = false }
            do {
                shareItem = try await Task.detached(priority: .userInitiated) {
                    let name = "ride_\(trip.id.prefix(8))"
                    if format == .json {
                        return try CustomShareableURL.temporaryFile(
                            TripArchiveTransfer.exportSingleTripJSON(trip), named: "\(name).json"
                        )
                    }
                    let text = try (format == .gpx
                        ? TripExportFormatter.exportMaskedGPXResult(
                            trip: trip, privacyZoneStore: PrivacyZoneStore.shared,
                            maskStartEndRegion: mask, startEndRadiusMeters: 300
                        )
                        : TripExportFormatter.exportMaskedCSVResult(
                            trip: trip, privacyZoneStore: PrivacyZoneStore.shared,
                            maskStartEndRegion: mask, startEndRadiusMeters: 300
                        )
                    ).get()
                    let ext = format == .gpx ? "gpx" : "csv"
                    return try CustomShareableURL.temporaryFile(Data(text.utf8), named: "\(name)_masked.\(ext)")
                }.value
            } catch {
                let prefix = format == .json ? "完整备份失败" : "脱敏导出已终止"
                exportErrorMessage = "\(prefix)：\(error.localizedDescription)"
            }
        }
    }

    private func saveNote() {
        isSavingNote = true
        noteSavedFeedback = false
        customStore.updateRecordedTripNote(id: currentTrip.id, note: noteDraft) { updated in
            isSavingNote = false
            if let updated {
                currentTrip = updated
                analyzedTrip = customStore.historyTrips.first { $0.id == updated.id } ?? updated
                noteDraft = updated.summary.note ?? ""
                noteSavedFeedback = true
            }
        }
    }

    private func collapsibleCard<Content: View>(
        title: String, icon: String, trailing: String?, tint: Color, isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.wrappedValue.toggle() }
            } label: {
                HStack {
                    CustomCardHeader(title: title, systemImage: icon, trailingText: trailing, tint: tint)
                    Image(systemName: isExpanded.wrappedValue ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if isExpanded.wrappedValue {
                content()
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func statCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func formatSpeedPercentiles(_ beh: RideBehaviorAnalysis) -> String {
        let p50 = beh.speedP50Kmh.map { String(format: "%.0f", $0) } ?? "--"
        let p85 = beh.speedP85Kmh.map { String(format: "%.0f", $0) } ?? "--"
        let p95 = beh.speedP95Kmh.map { String(format: "%.0f", $0) } ?? "--"
        return "\(p50) / \(p85) / \(p95) km/h"
    }

    private func speedZoneLabel(_ z: RideSpeedZone) -> String {
        switch z {
        case .stationary: return "静止"
        case .kmh0to10: return "2-10 km/h"
        case .kmh10to20: return "10-20"
        case .kmh20to30: return "20-30"
        case .kmh30to40: return "30-40"
        case .kmh40to50: return "40-50"
        case .kmh50to60: return "50-60"
        case .kmh60Plus: return "60+"
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - MapKit 分段热力着色渲染器（支持 5 模式 + 游标点 + 停车点 + 分段高亮）

private struct TripHeatmapMapView: UIViewRepresentable {
    let index: TripCursorIndex
    let mode: TripHeatmapMode
    let maxSpeedKmh: Double
    let peakPowerWatts: Double
    let cursorCoordinate: CLLocationCoordinate2D?
    let focusPeak: Bool
    let highlightRange: ClosedRange<TimeInterval>?
    let stopEvents: [RideStopEvent]
    let manualMarkers: [TripManualMarker]

    func makeCoordinator() -> Coordinator { Coordinator() }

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
        let coordinator = context.coordinator
        let points = index.displayPoints
        let needsRefit = coordinator.lastSource != index.source
        if needsRefit || coordinator.overlay?.mode != mode || coordinator.overlay?.maxSpeedKmh != maxSpeedKmh || coordinator.overlay?.peakPowerWatts != peakPowerWatts {
            if let old = coordinator.overlay { mapView.removeOverlay(old) }
            coordinator.lastSource = index.source
            let overlay = TripHeatmapOverlay(
                geometry: index.geometry, mode: mode, maxSpeedKmh: maxSpeedKmh,
                peakPowerWatts: peakPowerWatts, highlightRange: highlightRange
            )
            coordinator.overlay = overlay
            mapView.addOverlay(overlay, level: .aboveRoads)
            if needsRefit {
                    let rect = overlay.boundingMapRect
                    if !rect.isNull && !rect.isEmpty {
                        let padded = mapView.mapRectThatFits(rect, edgePadding: UIEdgeInsets(top: 32, left: 32, bottom: 32, right: 32))
                        mapView.setVisibleMapRect(padded, animated: false)
                    }
            }
        } else if let overlay = coordinator.overlay, overlay.highlightRange != highlightRange {
            overlay.highlightRange = highlightRange
            mapView.renderer(for: overlay)?.setNeedsDisplay()
        }

        if needsRefit || coordinator.lastStops != stopEvents || coordinator.lastMarkers != manualMarkers {
            coordinator.lastStops = stopEvents
            coordinator.lastMarkers = manualMarkers
            mapView.removeAnnotations(mapView.annotations.filter { $0 is TripEndpointAnnotation })
            if let first = points.first(where: \.hasValidCoordinate) {
                let d = TripGeoMath.toDisplayCoordinate(latitude: first.latitude, longitude: first.longitude)
                mapView.addAnnotation(TripEndpointAnnotation(
                    coordinate: CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude),
                    title: "起点", kind: .start
                ))
            }
            if let last = points.last(where: \.hasValidCoordinate) {
                let d = TripGeoMath.toDisplayCoordinate(latitude: last.latitude, longitude: last.longitude)
                mapView.addAnnotation(TripEndpointAnnotation(
                    coordinate: CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude),
                    title: "终点", kind: .end
                ))
            }
            for (idx, stop) in stopEvents.prefix(12).enumerated() {
                if let point = index.nearest(to: stop.startTimestamp) {
                    let d = TripGeoMath.toDisplayCoordinate(latitude: point.latitude, longitude: point.longitude)
                    mapView.addAnnotation(TripEndpointAnnotation(
                        coordinate: CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude),
                        title: "停车 #\(idx + 1) (\(Int(stop.durationSec.rounded()))s)", kind: .stop
                    ))
                }
            }
            for marker in manualMarkers {
                if marker.hasValidCoordinate, let lat = marker.latitude, let lon = marker.longitude {
                    let d = TripGeoMath.toDisplayCoordinate(latitude: lat, longitude: lon)
                    let markerTitle: String = {
                        if let note = marker.note, !note.isEmpty {
                            return "\(marker.kind.displayName)：\(note)"
                        }
                        return marker.kind.displayName
                    }()
                    mapView.addAnnotation(TripEndpointAnnotation(
                        coordinate: CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude),
                        title: markerTitle, kind: .manualMarker
                    ))
                }
            }
        }

        // Update interactive cursor annotation without redrawing full polyline
        let shouldCenterPeak = focusPeak && !coordinator.wasPeakSelected
        coordinator.wasPeakSelected = focusPeak
        if let cursorCoordinate {
            let d = TripGeoMath.toDisplayCoordinate(latitude: cursorCoordinate.latitude, longitude: cursorCoordinate.longitude)
            let displayCursor = CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
            if shouldCenterPeak {
                mapView.setRegion(MKCoordinateRegion(center: displayCursor, latitudinalMeters: 500, longitudinalMeters: 500), animated: false)
            }
            if let existing = context.coordinator.cursorAnnotation {
                existing.coordinate = displayCursor
            } else {
                let pin = TripCursorAnnotation(coordinate: displayCursor)
                context.coordinator.cursorAnnotation = pin
                mapView.addAnnotation(pin)
            }
        } else if let existing = context.coordinator.cursorAnnotation {
            mapView.removeAnnotation(existing)
            context.coordinator.cursorAnnotation = nil
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var lastSource: TripCursorSource?
        var overlay: TripHeatmapOverlay?
        var lastStops: [RideStopEvent] = []
        var lastMarkers: [TripManualMarker] = []
        var cursorAnnotation: TripCursorAnnotation?
        var wasPeakSelected = false

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let heatmap = overlay as? TripHeatmapOverlay {
                return TripHeatmapOverlayRenderer(heatmapOverlay: heatmap)
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let cursor = annotation as? TripCursorAnnotation {
                let id = "trip_cursor_pin"
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
                    ?? MKMarkerAnnotationView(annotation: cursor, reuseIdentifier: id)
                v.annotation = cursor
                v.markerTintColor = .systemIndigo
                v.glyphImage = UIImage(systemName: "scope")
                v.displayPriority = .required
                return v
            }
            guard let pin = annotation as? TripEndpointAnnotation else { return nil }
            let id = "trip_pin_\(pin.kind.rawValue)"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: pin, reuseIdentifier: id)
            view.annotation = pin
            switch pin.kind {
            case .start:
                view.markerTintColor = .systemGreen
                view.glyphImage = UIImage(systemName: "play.fill")
                view.displayPriority = .required
            case .end:
                view.markerTintColor = .systemRed
                view.glyphImage = UIImage(systemName: "flag.checkered")
                view.displayPriority = .required
            case .stop:
                view.markerTintColor = .systemOrange
                view.glyphImage = UIImage(systemName: "pause.fill")
                view.displayPriority = .defaultLow
            case .manualMarker:
                view.markerTintColor = .systemPink
                view.glyphImage = UIImage(systemName: "mappin")
                view.displayPriority = .defaultHigh
            }
            return view
        }
    }
}

private final class TripCursorAnnotation: NSObject, MKAnnotation {
    dynamic var coordinate: CLLocationCoordinate2D
    var title: String? { "当前游标" }
    init(coordinate: CLLocationCoordinate2D) { self.coordinate = coordinate }
}

private final class TripEndpointAnnotation: NSObject, MKAnnotation {
    enum Kind: String { case start, end, stop, manualMarker }
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let kind: Kind
    init(coordinate: CLLocationCoordinate2D, title: String, kind: Kind) {
        self.coordinate = coordinate; self.title = title; self.kind = kind
    }
}

private final class TripHeatmapOverlay: NSObject, MKOverlay {
    let geometry: TripHeatmapGeometry
    var boundingMapRect: MKMapRect { geometry.boundingMapRect }
    var coordinate: CLLocationCoordinate2D { geometry.coordinate }
    let mode: TripHeatmapMode
    let maxSpeedKmh: Double
    let peakPowerWatts: Double
    // MapKit can draw tiles concurrently while SwiftUI updates the selection.
    private let highlightLock = NSLock()
    private var selection: ClosedRange<TimeInterval>?
    var highlightRange: ClosedRange<TimeInterval>? {
        get { highlightLock.withLock { selection } }
        set { highlightLock.withLock { selection = newValue } }
    }

    init(geometry: TripHeatmapGeometry, mode: TripHeatmapMode, maxSpeedKmh: Double,
         peakPowerWatts: Double, highlightRange: ClosedRange<TimeInterval>?) {
        self.geometry = geometry
        self.mode = mode
        self.maxSpeedKmh = max(10.0, maxSpeedKmh)
        self.peakPowerWatts = max(500.0, peakPowerWatts)
        self.selection = highlightRange
    }
}

private struct TripHeatmapGeometry: Sendable {
    let segments: [ArraySlice<TripTrackPoint>]
    let segmentStarts: Set<Int>
    let validPointCount: Int
    let segmentMapPoints: [[MKMapPoint]]
    let minVoltage: Double, maxVoltage: Double
    let maxCellDelta: Double
    let minAltitude: Double, maxAltitude: Double
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(points: [TripTrackPoint], segments: [TripSegmentDescriptor]?) {
        let starts = Set((segments ?? []).dropFirst().map(\.pointStartIndex))
        segmentStarts = starts
        var splitSegs: [ArraySlice<TripTrackPoint>] = []
        var start = 0
        for i in points.indices {
            if !points[i].hasValidCoordinate {
                if start < i { splitSegs.append(points[start..<i]) }
                start = i + 1
            } else if start < i {
                let dt = points[i].timestamp - points[i - 1].timestamp
                if starts.contains(i) || !(dt > 0 && dt <= RideAnalyticsThresholds.default.maxContinuousGapSec) {
                    splitSegs.append(points[start..<i])
                    start = i
                }
            }
        }
        if start < points.count { splitSegs.append(points[start...]) }
        self.segments = splitSegs
        validPointCount = splitSegs.reduce(0) { $0 + $1.count }

        let volts = points.compactMap(\.voltageV).filter { $0 >= 10 && $0.isFinite }
        self.minVoltage = volts.min() ?? 60.0
        self.maxVoltage = max(self.minVoltage + 1.0, volts.max() ?? 84.0)
        self.maxCellDelta = Double(max(30, points.compactMap(\.cellDeltaMv).max() ?? 60))
        let alts = points.map(\.altitudeMeters).filter { $0 != 0 && $0.isFinite }
        self.minAltitude = alts.min() ?? 0.0
        self.maxAltitude = max(self.minAltitude + 1.0, alts.max() ?? 50.0)

        let segMPs = splitSegs.map { seg in
            seg.map { pt in
                let d = TripGeoMath.toDisplayCoordinate(latitude: pt.latitude, longitude: pt.longitude)
                return MKMapPoint(CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude))
            }
        }
        self.segmentMapPoints = segMPs

        var minX = Double.greatestFiniteMagnitude, minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
        for mps in segMPs {
            for mp in mps {
                minX = min(minX, mp.x); minY = min(minY, mp.y)
                maxX = max(maxX, mp.x); maxY = max(maxY, mp.y)
            }
        }
        if minX <= maxX && minY <= maxY && minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite {
            self.boundingMapRect = MKMapRect(x: minX, y: minY, width: max(400.0, maxX - minX), height: max(400.0, maxY - minY))
            self.coordinate = MKMapPoint(x: (minX + maxX) / 2.0, y: (minY + maxY) / 2.0).coordinate
        } else {
            self.boundingMapRect = .null
            self.coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        }
    }
}

private final class TripHeatmapOverlayRenderer: MKOverlayRenderer {
    private let heatmapOverlay: TripHeatmapOverlay
    init(heatmapOverlay: TripHeatmapOverlay) {
        self.heatmapOverlay = heatmapOverlay
        super.init(overlay: heatmapOverlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let segMPs = heatmapOverlay.geometry.segmentMapPoints
        let segPts = heatmapOverlay.geometry.segments
        let highlightRange = heatmapOverlay.highlightRange
        guard !segMPs.isEmpty else { return }

        let baseLineWidth = max(4.5, 6.0 / max(zoomScale, 0.0001))
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)

        // Subtle dark casing underneath — drawn per contiguous valid GPS segment (no cross-gap bridges).
        context.setLineWidth(baseLineWidth * 1.45)
        context.setStrokeColor(UIColor.black.withAlphaComponent(0.30).cgColor)
        context.beginPath()
        for mps in segMPs where mps.count >= 2 {
            for (idx, mp) in mps.enumerated() {
                let p = point(for: mp)
                if idx == 0 { context.move(to: p) } else { context.addLine(to: p) }
            }
        }
        context.strokePath()

        for segIdx in 0..<min(segMPs.count, segPts.count) {
            let mps = segMPs[segIdx]
            let pts = segPts[segIdx]
            guard mps.count >= 2 else { continue }
            for i in 0..<(mps.count - 1) {
                let a = pts[pts.startIndex + i], b = pts[pts.startIndex + i + 1]
                let inHighlight: Bool = {
                    guard let hr = highlightRange else { return true }
                    return b.timestamp >= hr.lowerBound && a.timestamp <= hr.upperBound
                }()
                let color = segmentColor(for: a, next: b).withAlphaComponent(inHighlight ? 1.0 : 0.22)
                context.setLineWidth(inHighlight ? baseLineWidth : baseLineWidth * 0.75)
                context.setStrokeColor(color.cgColor)
                context.beginPath()
                context.move(to: point(for: mps[i]))
                context.addLine(to: point(for: mps[i + 1]))
                context.strokePath()
            }
        }
        context.restoreGState()
    }

    private func segmentColor(for a: TripTrackPoint, next b: TripTrackPoint) -> UIColor {
        let geometry = heatmapOverlay.geometry
        switch heatmapOverlay.mode {
        case .speed:
            let sa = a.validSpeedKmh ?? b.validSpeedKmh ?? 0.0
            let sb = b.validSpeedKmh ?? a.validSpeedKmh ?? 0.0
            let t = min(1.0, max(0.0, ((sa + sb) * 0.5) / heatmapOverlay.maxSpeedKmh))
            return interpolateStops(t: t, stops: [
                (0.00, 0.15, 0.45, 0.98), (0.30, 0.08, 0.78, 0.88),
                (0.55, 0.16, 0.82, 0.38), (0.80, 0.98, 0.68, 0.10), (1.00, 0.95, 0.22, 0.22)
            ])
        case .power:
            let avgP = ((a.powerWatts ?? 0) + (b.powerWatts ?? (a.powerWatts ?? 0))) * 0.5
            if avgP < -50.0 { return UIColor(red: 0.12, green: 0.82, blue: 0.45, alpha: 1.0) }
            let t = min(1.0, max(0.0, avgP / heatmapOverlay.peakPowerWatts))
            return interpolateStops(t: t, stops: [
                (0.00, 0.16, 0.72, 0.96), (0.45, 0.22, 0.46, 0.96),
                (0.75, 0.98, 0.58, 0.12), (1.00, 0.95, 0.18, 0.24)
            ])
        case .voltage:
            guard let v = a.voltageV ?? b.voltageV else { return .systemGray }
            let t = min(1.0, max(0.0, (v - geometry.minVoltage) / max(1e-6, geometry.maxVoltage - geometry.minVoltage)))
            return interpolateStops(t: t, stops: [(0.0, 0.95, 0.22, 0.22), (0.5, 0.98, 0.72, 0.10), (1.0, 0.15, 0.78, 0.42)])
        case .cellDelta:
            guard let d = a.cellDeltaMv ?? b.cellDeltaMv else { return .systemGray }
            let t = min(1.0, max(0.0, Double(d) / geometry.maxCellDelta))
            return interpolateStops(t: t, stops: [(0.0, 0.15, 0.78, 0.42), (0.5, 0.98, 0.72, 0.10), (1.0, 0.95, 0.22, 0.22)])
        case .altitude:
            let avgAlt = (a.altitudeMeters + b.altitudeMeters) * 0.5
            let t = min(1.0, max(0.0, (avgAlt - geometry.minAltitude) / max(1e-6, geometry.maxAltitude - geometry.minAltitude)))
            return interpolateStops(t: t, stops: [(0.0, 0.10, 0.68, 0.78), (0.5, 0.20, 0.80, 0.40), (1.0, 0.96, 0.54, 0.14)])
        }
    }

    private func interpolateStops(t: Double, stops: [(Double, CGFloat, CGFloat, CGFloat)]) -> UIColor {
        guard let first = stops.first, let last = stops.last else { return .systemBlue }
        if t <= first.0 { return UIColor(red: first.1, green: first.2, blue: first.3, alpha: 1.0) }
        if t >= last.0 { return UIColor(red: last.1, green: last.2, blue: last.3, alpha: 1.0) }
        for i in 0..<(stops.count - 1) {
            let s0 = stops[i], s1 = stops[i + 1]
            if t >= s0.0 && t <= s1.0 {
                let frac = CGFloat((t - s0.0) / max(1e-6, s1.0 - s0.0))
                return UIColor(red: s0.1 + (s1.1 - s0.1) * frac, green: s0.2 + (s1.2 - s0.2) * frac, blue: s0.3 + (s1.3 - s0.3) * frac, alpha: 1.0)
            }
        }
        return .systemBlue
    }
}
#endif
