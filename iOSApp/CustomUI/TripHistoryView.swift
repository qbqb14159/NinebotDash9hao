// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import Combine

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

private enum TripHistoryMainTab: String, CaseIterable, Identifiable {
    case history = "历史行程"
    case stats = "数据统计"
    case extensions = "车辆与扩展"
    var id: String { rawValue }
}

private final class TripHistoryState: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private var subscriptions = Set<AnyCancellable>()
    private var trips: [RecordedTrip] = []
    private let extStore = RideV3ExtensionStore.shared
    private(set) var totalDistanceKm = 0.0
    private(set) var totalDurationSec = 0.0
    private(set) var overallAvgWhPerKm: Double?
    private(set) var tags: [String] = []
    private(set) var unassignedCount = 0
    private(set) var filteredTrips: [RecordedTrip] = []
    var selectedTag = "" {
        willSet { objectWillChange.send() }
        didSet { filterTrips() }
    }

    init(store: CustomFeatureStore) {
        // Consume published values directly: @Published emits before the store mutates.
        store.$recordedTrips.sink { [weak self] trips in
            self?.replaceTrips(trips)
        }.store(in: &subscriptions)
        extStore.$metadataRevision.sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            self.tags = self.extStore.allKnownTags
            if !self.selectedTag.isEmpty && !self.tags.contains(self.selectedTag) {
                self.selectedTag = ""
            } else {
                self.filterTrips()
            }
        }.store(in: &subscriptions)

        observe(store.$undoableEdits)
        store.$manualMarkersRevision.sink { [weak self] _ in
            guard let self else { return }
            let count = TripManualMarkerStore.shared.unassignedMarkers().count
            guard count != self.unassignedCount else { return }
            self.objectWillChange.send()
            self.unassignedCount = count
        }.store(in: &subscriptions)
        observe(store.$parkingLocationRevision)
        observe(store.$privacyZonesRevision)
        observe(store.$pendingFailedTrips)
        observe(store.$recoverableTripDrafts)
        observe(store.$tripPersistenceErrorBanner)
        observe(store.$isCloudSyncBlockedByIncompleteRestore)
    }

    private func observe<Value>(_ publisher: Published<Value>.Publisher) {
        publisher.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &subscriptions)
    }

    private func replaceTrips(_ trips: [RecordedTrip]) {
        objectWillChange.send()
        self.trips = trips
        totalDistanceKm = 0
        totalDurationSec = 0
        var validKm = 0.0
        var netWh = 0.0
        for trip in trips {
            let s = trip.summary
            totalDistanceKm += s.distanceKm
            totalDurationSec += s.durationSec
            if s.distanceKm >= 0.1 && (s.consumedWh > 0.01 || s.regenWh > 0.01) {
                validKm += s.distanceKm
                netWh += s.consumedWh - s.regenWh
            }
        }
        overallAvgWhPerKm = validKm >= 0.1 && netWh > 0.01 ? netWh / validKm : nil
        filterTrips()
    }

    private func filterTrips() {
        filteredTrips = selectedTag.isEmpty ? trips : trips.filter {
            extStore.metadataByTripId[$0.id]?.tags.contains(selectedTag) == true
        }
    }
}

/// 功能 #6（V3 升级）：骑行黑匣子主页面（历史行程 | 数据统计 | 车辆与扩展 + 方案 B iCloud 文件夹同步 + 导入/导出备份）
struct TripHistoryView: View {
    let customStore: CustomFeatureStore
    @ObservedObject private var cloudFolderManager = TripCloudFolderManager.shared
    private let extStore = RideV3ExtensionStore.shared
    @StateObject private var history: TripHistoryState

    init(customStore: CustomFeatureStore) {
        self.customStore = customStore
        _history = StateObject(wrappedValue: TripHistoryState(store: customStore))
    }

    @State private var selectedTab: TripHistoryMainTab = .history
    @State private var tripPendingDelete: RecordedTrip?
    @State private var draftPendingDiscard: RecoverableTripDraft?
    @State private var liveDistanceKm: Double = 0
    @State private var livePointCount: Int = 0
    @State private var showFolderPicker = false
    @State private var showFileImporter = false
    @State private var confirmUnbindFolder = false
    @State private var shareItem: CustomShareableURL?
    @State private var isPreparingExport = false
    @State private var transferAlertTitle: String = ""
    @State private var transferAlertMessage: String?
    @State private var isMergeSelectionMode: Bool = false
    @State private var selectedMergeTripIds: Set<String> = []
    @State private var showMergePreviewSheet: Bool = false
    @State private var showUndoEditsSheet: Bool = false
    @State private var showUnassignedMarkersSheet: Bool = false
    @State private var showParkingLocationSheet: Bool = false
    @State private var showPrivacyZonesSheet: Bool = false
    @State private var pendingBackupPreviewURL: CustomShareableURL? = nil

    private var importAllowedTypes: [UTType] {
        var types: [UTType] = [.json, .xml, .commaSeparatedText]
        if let gpx = UTType(filenameExtension: "gpx") {
            types.append(gpx)
        }
        return types
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("视图", selection: $selectedTab) {
                    ForEach(TripHistoryMainTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)

                switch selectedTab {
                case .history:
                    historyTabContent
                case .stats:
                    TripHistoryStatsView(customStore: customStore, extStore: extStore)
                case .extensions:
                    TripVehicleExtensionsView(customStore: customStore, extStore: extStore)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("骑行记录")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        exportAllBackupBundle()
                    } label: {
                        Label("导出全部备份 (.ndtrips.json)", systemImage: "archivebox")
                    }
                    .disabled(customStore.recordedTrips.isEmpty || isPreparingExport)

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("导入与恢复预览 (JSON / GPX / CSV)", systemImage: "square.and.arrow.down")
                    }

                    Divider()

                    Button {
                        showParkingLocationSheet = true
                    } label: {
                        Label("停车位置与寻车", systemImage: "parkingsign.circle")
                    }

                    Button {
                        showPrivacyZonesSheet = true
                    } label: {
                        Label("隐私区域管理", systemImage: "shield.lefthalf.filled")
                    }

                    Divider()

                    Button {
                        isMergeSelectionMode.toggle()
                        if !isMergeSelectionMode {
                            selectedMergeTripIds.removeAll()
                        }
                    } label: {
                        Label(isMergeSelectionMode ? "退出合并多选" : "合并多条行程", systemImage: "arrow.triangle.merge")
                    }
                    .disabled(customStore.recordedTrips.count < 2)

                    if !customStore.undoableEdits.isEmpty {
                        Button {
                            showUndoEditsSheet = true
                        } label: {
                            Label("撤销行程编辑 (\(customStore.undoableEdits.count))", systemImage: "arrow.uturn.backward.circle")
                        }
                    }

                    Divider()

                    Button {
                        showFolderPicker = true
                    } label: {
                        Label(
                            cloudFolderManager.isBound ? "更换同步文件夹" : "绑定 iCloud / 本地同步文件夹",
                            systemImage: "folder.badge.gearshape"
                        )
                    }

                    if cloudFolderManager.isBound {
                        Button {
                            cloudFolderManager.syncNow()
                        } label: {
                            Label("立即双向同步", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(cloudFolderManager.isSyncing)

                        Button(role: .destructive) {
                            confirmUnbindFolder = true
                        } label: {
                            Label("解除文件夹绑定", systemImage: "link.badge.minus")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            customStore.reloadRecordedTrips()
            refreshLiveSessionStats()
        }
        .refreshable {
            customStore.reloadRecordedTrips()
            if cloudFolderManager.isBound {
                cloudFolderManager.syncNow()
            }
            refreshLiveSessionStats()
        }
        .sheet(isPresented: $showFolderPicker) {
            TripFolderPickerSheet { url in
                showFolderPicker = false
                cloudFolderManager.bindFolder(url: url)
            }
        }
        .overlay(alignment: .top) {
            if isPreparingExport {
                ProgressView("正在准备导出…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .sheet(item: $shareItem) { item in
            CustomActivityShareSheet(item: item)
        }
        .sheet(isPresented: $showMergePreviewSheet) {
            let chosen = customStore.recordedTrips.filter { selectedMergeTripIds.contains($0.id) }
            TripMergePreviewSheet(
                selectedTrips: chosen,
                customStore: customStore,
                extStore: extStore,
                onMerged: { _ in
                    selectedMergeTripIds.removeAll()
                    isMergeSelectionMode = false
                }
            )
        }
        .sheet(isPresented: $showUndoEditsSheet) {
            TripUndoableEditsSheet(customStore: customStore, extStore: extStore)
        }
        .sheet(isPresented: $showUnassignedMarkersSheet) {
            UnassignedManualMarkersSheetView(customStore: customStore)
        }
        .sheet(isPresented: $showParkingLocationSheet) {
            NavigationStack {
                ParkingLocationView(customStore: customStore)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showParkingLocationSheet = false }
                        }
                    }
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
        .sheet(item: $pendingBackupPreviewURL) { item in
            BackupRestorePreviewView(
                fileURL: item.url,
                customStore: customStore,
                extStore: extStore,
                activeSyncScopeId: TripCloudFolderManager.sharedBindingState.currentScopeId(),
                onRestoreCompleted: {
                    customStore.reloadRecordedTrips()
                }
            )
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: importAllowedTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                // Mandatory preview-before-restore: never import directly without BackupRestorePreviewView.
                pendingBackupPreviewURL = CustomShareableURL(url: url)
            case .failure(let error):
                transferAlertTitle = "选择文件失败"
                transferAlertMessage = error.localizedDescription
            }
        }
        .alert(
            transferAlertTitle,
            isPresented: Binding(
                get: { transferAlertMessage != nil },
                set: { if !$0 { transferAlertMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) { transferAlertMessage = nil }
        } message: {
            Text(transferAlertMessage ?? "")
        }
        .confirmationDialog(
            "解除同步文件夹绑定？",
            isPresented: $confirmUnbindFolder,
            titleVisibility: .visible
        ) {
            Button("解除绑定", role: .destructive) {
                cloudFolderManager.unbindFolder()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("解除后将停止自动同步，已保存在本地和 iCloud 文件夹中的骑行记录均会保留。")
        }
        .confirmationDialog(
            "删除这条骑行记录？",
            isPresented: Binding(
                get: { tripPendingDelete != nil },
                set: { if !$0 { tripPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = tripPendingDelete {
                Button("删除", role: .destructive) {
                    customStore.deleteRecordedTrip(id: target.id)
                    tripPendingDelete = nil
                }
            }
            Button("取消", role: .cancel) {
                tripPendingDelete = nil
            }
        } message: {
            Text("删除后将从本地文档目录移除该趟轨迹与统计文件，无法恢复。")
        }
        .confirmationDialog(
            "放弃这条未保存的骑行草稿？",
            isPresented: Binding(
                get: { draftPendingDiscard != nil },
                set: { if !$0 { draftPendingDiscard = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = draftPendingDiscard {
                Button("确认放弃", role: .destructive) {
                    customStore.discardDraft(sessionId: target.sessionId)
                    draftPendingDiscard = nil
                }
            }
            Button("取消", role: .cancel) {
                draftPendingDiscard = nil
            }
        } message: {
            Text("放弃后将永久删除该草稿记录且无法恢复；若草稿正被待重试行程依赖，系统将自动阻止单独删除。")
        }
    }

    @ViewBuilder
    private var historyTabContent: some View {
        summaryOverviewCard
        quickUtilityEntriesRow
        cloudSyncCard

        if let errorText = customStore.tripPersistenceErrorBanner {
            persistenceErrorBanner(errorText)
        }

        let unassignedCount = history.unassignedCount
        if unassignedCount > 0 {
            UnassignedManualMarkersBanner(count: unassignedCount) {
                showUnassignedMarkersSheet = true
            }
        }

        if !customStore.pendingFailedTrips.isEmpty {
            pendingRetryListCard
        }

        if !customStore.recoverableTripDrafts.isEmpty {
            recoverableDraftsCard
        }

        if liveDistanceKm >= TripRecorderStore.defaultMinimumDistanceKm {
            activeSessionBanner
        }

        if !customStore.recordedTrips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tagFilterChip(title: "全部 (\(customStore.recordedTrips.count))", selected: history.selectedTag.isEmpty) {
                        history.selectedTag = ""
                    }
                    ForEach(history.tags, id: \.self) { tag in
                        tagFilterChip(title: "#\(tag)", selected: history.selectedTag == tag) {
                            history.selectedTag = (history.selectedTag == tag) ? "" : tag
                        }
                    }
                }
            }
        }

        if isMergeSelectionMode {
            HStack(spacing: 10) {
                Text("已选 \(selectedMergeTripIds.count) 条行程")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("取消") {
                    selectedMergeTripIds.removeAll()
                    isMergeSelectionMode = false
                }
                .font(.caption)
                Button("预览合并") {
                    showMergePreviewSheet = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(selectedMergeTripIds.count < 2)
            }
            .padding(12)
            .customNativeCard()
        }

        if history.filteredTrips.isEmpty {
            emptyStateCard
        } else {
            LazyVStack(spacing: 12) {
                if isMergeSelectionMode {
                    ForEach(history.filteredTrips) { trip in
                        let isSelected = selectedMergeTripIds.contains(trip.id)
                        Button {
                            if isSelected {
                                selectedMergeTripIds.remove(trip.id)
                            } else {
                                selectedMergeTripIds.insert(trip.id)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                tripRowCard(trip)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    ForEach(history.filteredTrips) { trip in
                        NavigationLink {
                            TripDetailView(trip: trip, customStore: customStore)
                        } label: {
                            tripRowCard(trip)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                exportSingleTripJSON(trip)
                            } label: {
                                Label("导出单条 JSON", systemImage: "square.and.arrow.up")
                            }
                            .disabled(isPreparingExport)
                            Button(role: .destructive) {
                                tripPendingDelete = trip
                            } label: {
                                Label("删除行程", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private func tagFilterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? Color.blue : Color.secondary.opacity(0.14), in: Capsule())
                .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var cloudSyncCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "iCloud / 文件夹自动同步",
                systemImage: cloudFolderManager.isBound ? "icloud.and.arrow.up.fill" : "folder.badge.plus",
                trailingText: cloudFolderManager.isBound ? "已绑定" : "未开启",
                tint: cloudFolderManager.isBound ? .blue : .secondary
            )

            if cloudFolderManager.isBound {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cloudFolderManager.folderDisplayName ?? "同步文件夹")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let summary = cloudFolderManager.lastSyncSummary {
                            let timeText = cloudFolderManager.lastSyncedAt.map {
                                Self.formatDateHeader($0.timeIntervalSince1970)
                            } ?? ""
                            Text(timeText.isEmpty ? summary : "\(timeText) · \(summary)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("归档、编辑备注或删除行程时将自动同步至此文件夹")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }

                if let err = cloudFolderManager.lastSyncError, !err.isEmpty {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }

                HStack(spacing: 8) {
                    Button {
                        cloudFolderManager.syncNow()
                    } label: {
                        if cloudFolderManager.isSyncing {
                            ProgressView()
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                        } else {
                            Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(cloudFolderManager.isSyncing)

                    Button("更换") {
                        showFolderPicker = true
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("解绑", role: .destructive) {
                        confirmUnbindFolder = true
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                Text("选择任意 iCloud Drive 或本地文件夹，无需付费开发者账号，即可在骑行归档/改备注/删除时自动双向同步，并支持与 Android 端互导。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label("选择同步文件夹", systemImage: "folder.badge.plus")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("导入记录", systemImage: "square.and.arrow.down")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func exportAllBackupBundle() {
        let vehicleProfiles = extStore.buildVehicleProfilesMap()
        let sidecar = extStore.sidecarStore
        prepareExport(errorTitle: "导出备份失败") {
            try CustomShareableURL.temporaryExport { directory in
                try TripArchiveTransfer.exportBackupBundleFile(
                    from: TripRecorderStore.shared,
                    sidecarStore: sidecar,
                    manualMarkerStore: TripManualMarkerStore.shared,
                    vehicleProfileStore: VehicleProfileRegistryStore.shared,
                    vehicleProfiles: vehicleProfiles.isEmpty ? nil : vehicleProfiles,
                    in: directory
                )
            }
        }
    }

    private func exportSingleTripJSON(_ trip: RecordedTrip) {
        prepareExport(errorTitle: "导出 JSON 失败") {
            try CustomShareableURL.temporaryFile(
                TripArchiveTransfer.exportSingleTripJSON(trip), named: "ride_\(trip.id.prefix(8)).json"
            )
        }
    }

    private func prepareExport(
        errorTitle: String,
        write: @escaping @Sendable () throws -> CustomShareableURL
    ) {
        guard !isPreparingExport, shareItem == nil else { return }
        isPreparingExport = true
        Task { @MainActor in
            defer { isPreparingExport = false }
            do {
                shareItem = try await Task.detached(priority: .userInitiated, operation: write).value
            } catch {
                transferAlertTitle = errorTitle
                transferAlertMessage = error.localizedDescription
            }
        }
    }

    private func refreshLiveSessionStats() {
        liveDistanceKm = CustomRideSessionHub.shared.currentSessionDistanceKm
        livePointCount = CustomRideSessionHub.shared.totalRecordedTrackPointCount
    }

    private func persistenceErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
            if customStore.isCloudSyncBlockedByIncompleteRestore {
                Button("重试恢复") {
                    customStore.retryBackupRestoreStartupRecovery()
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.mini)
            }
            Button {
                customStore.dismissPersistenceError()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.75)
        )
    }

    private var pendingRetryListCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "待重试保存的行程",
                systemImage: "arrow.triangle.2.circlepath.circle.fill",
                trailingText: "\(customStore.pendingFailedTrips.count) 趟",
                tint: .orange
            )
            ForEach(customStore.pendingFailedTrips) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(
                            format: "%@ · %.2f km · %@",
                            Self.formatDateHeader(item.trip.summary.startedAt),
                            item.trip.summary.distanceKm,
                            Self.formatDuration(item.trip.summary.durationSec)
                        ))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        Text("\(item.lastErrorMessage)（已尝试 \(item.retryCount) 次）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("立即重试") {
                        customStore.retryFailedTrip(sessionId: item.id)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var recoverableDraftsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "未保存骑行草稿（可恢复）",
                systemImage: "clock.arrow.circlepath",
                trailingText: "\(customStore.recoverableTripDrafts.count) 趟",
                tint: .blue
            )
            ForEach(customStore.recoverableTripDrafts) { draft in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.formatDateHeader(draft.startedAt))
                            .font(.caption.weight(.semibold).monospacedDigit())
                        Text(String(
                            format: "%.2f km · %@ · %d 个轨迹点",
                            draft.distanceKm,
                            Self.formatDuration(draft.durationSec),
                            draft.trackPointCount
                        ))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Button("放弃", role: .destructive) {
                            draftPendingDiscard = draft
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("恢复保存") {
                            customStore.recoverDraft(sessionId: draft.sessionId)
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var quickUtilityEntriesRow: some View {
        let _ = customStore.parkingLocationRevision
        let _ = customStore.privacyZonesRevision
        let parkedCount = ParkingLocationStore.shared.allParkingLocations().count
        let privacyHealth = PrivacyZoneStore.shared.storageState
        let enabledPrivacyCount = PrivacyZoneStore.shared.enabledZones().count

        return HStack(spacing: 10) {
            Button {
                showParkingLocationSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "parkingsign.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("停车位置与寻车")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(parkedCount > 0 ? "已记录 \(parkedCount) 辆车位置" : "暂无停车记录")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .customNativeCard()
            }
            .buttonStyle(.plain)

            Button {
                showPrivacyZonesSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: privacyHealth.isHealthy ? "shield.lefthalf.filled" : "exclamationmark.shield.fill")
                        .font(.title3)
                        .foregroundStyle(privacyHealth.isHealthy ? .cyan : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("隐私区域管理")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(
                            privacyHealth.isHealthy
                                ? (enabledPrivacyCount > 0 ? "已启用 \(enabledPrivacyCount) 个区域" : "未添加自定义区域")
                                : "存储异常（已安全保护）"
                        )
                            .font(.caption2)
                            .foregroundStyle(privacyHealth.isHealthy ? Color.secondary : Color.orange)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .customNativeCard()
            }
            .buttonStyle(.plain)
        }
    }

    private var summaryOverviewCard: some View {
        VStack(spacing: 12) {
            CustomCardHeader(
                title: "黑匣子累计统计",
                systemImage: "record.circle.fill",
                trailingText: "\(customStore.recordedTrips.count) 趟",
                tint: .blue
            )

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 10
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("累计里程")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.1f km", history.totalDistanceKm))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    Text("累计时长")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(Self.formatDuration(history.totalDurationSec))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    Text("平均能耗")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(history.overallAvgWhPerKm.map { String(format: "%.0f Wh/km", $0) } ?? "--")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var activeSessionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("当前行程记录中")
                    .font(.subheadline.weight(.semibold))
                Text(String(format: "已记录 %.2f km · %d 个轨迹点", liveDistanceKm, livePointCount))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("保存归档") {
                customStore.archiveCurrentRideNow(reason: "manual")
                refreshLiveSessionStats()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.green.opacity(0.30), lineWidth: 0.75)
        )
    }

    private var emptyStateCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "map.circle")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(history.selectedTag.isEmpty ? "暂无骑行记录" : "该标签下暂无骑行记录")
                .font(.headline)
            Text("开始投屏或持续车速超过 3 km/h 将自动开启记录；熄火/断连 5 秒或手动归档时自动保存（短于 100 米的挪车会自动过滤）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 36)
        .customNativeCard()
    }

    private func tripRowCard(_ trip: RecordedTrip) -> some View {
        HistoryRow(s: trip.summary, pointCount: trip.trackPoints.count,
                   tags: extStore.metadataByTripId[trip.id]?.tags ?? []).equatable()
    }
}

private struct HistoryRow: View, Equatable {
    let s: CustomTripArchiveSummary
    let pointCount: Int
    let tags: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(TripHistoryView.formatDateHeader(s.startedAt))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                HStack(spacing: 6) {
                    if pointCount > 0 {
                        Text("\(pointCount) 点")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                    Text(TripHistoryView.reasonLabel(s.archiveReason))
                        .font(.caption2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            HStack(spacing: 0) {
                rowMetric(title: "里程", value: String(format: "%.2f km", s.distanceKm))
                rowMetric(title: "时长", value: TripHistoryView.formatDuration(s.durationSec))
                rowMetric(title: "均速", value: String(format: "%.1f km/h", s.avgSpeedKmh))
                rowMetric(
                    title: "能耗",
                    value: s.avgWhPerKm.map { String(format: "%.0f Wh/km", $0) } ?? "--"
                )
            }

            if !tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(tags.prefix(4), id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.pink.opacity(0.12), in: Capsule())
                            .foregroundStyle(.pink)
                    }
                }
            }

            if let note = s.note, !note.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "note.text")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
        .customNativeCard(cornerRadius: 14)
    }

    private func rowMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

extension TripHistoryView {
    private static let dateHeaderFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy/MM/dd HH:mm"
        return df
    }()

    static func formatDateHeader(_ ts: TimeInterval) -> String {
        let df = dateHeaderFormatter
        if df.timeZone != TimeZone.current { df.timeZone = .current }
        return df.string(from: Date(timeIntervalSince1970: ts))
    }

    static func formatDuration(_ sec: TimeInterval) -> String {
        let total = max(0, Int(sec.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%dh %02dm", h, m)
        }
        return String(format: "%02d:%02d", m, s)
    }

    static func reasonLabel(_ raw: String) -> String {
        switch raw {
        case PowerOffAutoStopReason.bleDisconnected.rawValue: return "断连归档"
        case PowerOffAutoStopReason.vehiclePoweredOff.rawValue: return "熄火归档"
        case "stop_streaming", "stop_stream": return "停流归档"
        case "reset_trip": return "清零前归档"
        case "crash_recovery": return "异常恢复"
        case "gpx_import": return "GPX 导入"
        default: return "手动保存"
        }
    }
}
#endif
