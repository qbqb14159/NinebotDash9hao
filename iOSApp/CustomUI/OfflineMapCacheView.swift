// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// F08：底图源离线能力说明、网络/仪表热点真实状态与本地 MBTiles 离线包管理页面。
struct OfflineMapCacheView: View {
    @ObservedObject var customStore: CustomFeatureStore
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var showClearAllConfirm = false
    @State private var packPendingDelete: LocalMBTilesPack? = nil

    private static let supportedMBTilesTypes: [UTType] = {
        var types: [UTType] = []
        if let mbt = UTType(filenameExtension: "mbtiles") {
            types.append(mbt)
        }
        if let sqlite = UTType(filenameExtension: "sqlite") {
            types.append(sqlite)
        }
        types.append(.database)
        types.append(.data)
        return types
    }()

    var body: some View {
        Form {
            currentProviderCapabilitySection
            networkAndRuntimeStatusSection
            localMBTilesManagementSection
            corridorWarmupSection
            disclaimerSection
        }
        .navigationTitle("底图与离线地图包")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            customStore.reloadMBTilesStoreState()
            customStore.refreshMapTileRuntimeStatus()
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: Self.supportedMBTilesTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    customStore.importLocalMBTiles(from: url)
                }
            case .failure(let err):
                // 仅在界面反馈选择失败，不触碰已有受管文件
                _ = err
            }
        }
        .alert("确认清空全部离线地图包？", isPresented: $showClearAllConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空全部", role: .destructive) {
                customStore.clearAllMBTilesPacks()
            }
        } message: {
            Text("仅删除 App 受管目录中的离线包副本与内存预热缓存，不会修改或删除您原始导入的外部 MBTiles 文件。")
        }
        .alert(
            "删除离线地图包？",
            isPresented: Binding(
                get: { packPendingDelete != nil },
                set: { if !$0 { packPendingDelete = nil } }
            )
        ) {
            Button("取消", role: .cancel) { packPendingDelete = nil }
            Button("删除", role: .destructive) {
                if let pack = packPendingDelete {
                    customStore.deleteMBTilesPack(id: pack.id)
                }
                packPendingDelete = nil
            }
        } message: {
            if let pack = packPendingDelete {
                Text("将删除受管副本「\(pack.displayName)」（\(formatBytes(pack.fileSizeBytes))），原始外部文件不受影响。")
            }
        }
    }

    // MARK: - 1. 当前底图源与官方许可能力说明

    private var currentProviderCapabilitySection: some View {
        let cap = MapTileProviderOfflineCapability.capability(for: customStore.mapTileProvider)
        return Section {
            Picker("当前投屏底图源", selection: $customStore.mapTileProvider) {
                ForEach(MapTileProviderMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: cap.supportsPersistentOfflineCache ? "checkmark.shield.fill" : "info.circle.fill")
                        .foregroundStyle(cap.supportsPersistentOfflineCache ? .green : .orange)
                    Text(cap.badgeText)
                        .font(.subheadline.weight(.semibold))
                }
                Text(cap.cacheScopeSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(cap.licenseNotice)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } header: {
            Text("底图源与离线能力")
        }
    }

    // MARK: - 2. 实时网络、仪表热点与底图降级状态

    private var networkAndRuntimeStatusSection: some View {
        let net = customStore.mapNetworkConnectivityState
        let rt = customStore.mapTileRuntimeStatus
        return Section {
            HStack {
                Label("网络链路状态", systemImage: net.isDashboardHotspot ? "wifi.exclamationmark" : (net.isOfflineOrDegraded ? "wifi.slash" : "wifi"))
                    .foregroundStyle(net.isDashboardHotspot || net.isOfflineOrDegraded ? .orange : .primary)
                Spacer()
                Text(net.shortLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(net.isConfirmedInternetWifi ? .green : (net.isDashboardHotspot || net.isOfflineOrDegraded ? .orange : .secondary))
            }

            Text(net.detailDescription)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Text("当前会话内存缓存")
                Spacer()
                Text("\(rt.memoryCachedTileCount) 格")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let missReason = rt.lastOfflineMissingReason, customStore.mapTileProvider == .localMBTiles {
                Label(missReason, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if rt.consecutiveFailures > 0, customStore.mapTileProvider != .localMBTiles {
                Label(
                    "在线底图弱网降级（连续失败 \(rt.consecutiveFailures) 次，冷却中 \(rt.cooldownCellCount) 格），投屏渲染已非阻塞保持矢量路线。",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            Button {
                customStore.clearSessionMapTileCache()
            } label: {
                Label("清空当前会话内存底图缓存", systemImage: "trash")
            }
        } header: {
            Text("网络与底图实时状态")
        } footer: {
            Text("网络状态结合系统路径、仪表热点子网与真实业务请求回执判定，不发起额外外部探测，且不会将仪表热点误判为可联网 Wi-Fi。")
        }
    }

    // MARK: - 3. 本地 MBTiles 离线地图包管理

    private var localMBTilesManagementSection: some View {
        Section {
            if case .corrupted(let detail) = customStore.mbtilesStorageState {
                Label("离线包索引损坏已进入保护状态：\(detail)", systemImage: "exclamationmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if case .readFailed(let detail) = customStore.mbtilesStorageState {
                Label("离线包索引读取失败：\(detail)", systemImage: "exclamationmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("已用离线包空间")
                    Spacer()
                    Text("\(formatBytes(customStore.mbtilesTotalUsedBytes)) / \(formatBytes(customStore.mbtilesQuotaBytes))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(
                    value: Double(min(customStore.mbtilesTotalUsedBytes, customStore.mbtilesQuotaBytes)),
                    total: Double(max(1, customStore.mbtilesQuotaBytes))
                )
                .tint(.blue)
            }
            .padding(.vertical, 2)

            if !customStore.mbtilesPendingCleanupFiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        "有 \(customStore.mbtilesPendingCleanupFiles.count) 个残留受管文件尚未释放（占用 \(formatBytes(customStore.mbtilesReclaimableBytes))，已计入配额）。",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                    Button {
                        customStore.retryMBTilesPendingCleanups()
                    } label: {
                        Label("重试清理残留文件", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding(.vertical, 2)
            }

            if customStore.mbtilesImportInProgress {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("正在校验并导入本地 MBTiles 包…")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(Int((customStore.mbtilesImportProgress * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: customStore.mbtilesImportProgress, total: 1.0)
                    Button(role: .destructive) {
                        customStore.cancelMBTilesImport()
                    } label: {
                        Label("取消导入", systemImage: "xmark.circle")
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding(.vertical, 4)
            } else {
                Button {
                    showFileImporter = true
                } label: {
                    Label("导入本地 MBTiles 栅格地图包", systemImage: "square.and.arrow.down")
                }
            }

            if let err = customStore.mbtilesImportError, !err.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                    if customStore.mbtilesLastFailedSourceURL != nil {
                        Button {
                            customStore.retryLastFailedMBTilesImport()
                        } label: {
                            Label("重试导入上次失败的地图包", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }

            if customStore.mbtilesPacks.isEmpty {
                Text("尚未导入本地 MBTiles 包。请自行准备合法授权的栅格 MBTiles（PNG / JPEG / WebP），导入时会复制到受管目录，不修改原文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(customStore.mbtilesPacks) { pack in
                    packRow(pack)
                }

                Button(role: .destructive) {
                    showClearAllConfirm = true
                } label: {
                    Label("清空全部已导入离线包", systemImage: "trash.fill")
                }
            }
        } header: {
            Text("本地 MBTiles 离线地图包")
        } footer: {
            Text("仅支持 PNG / JPEG / WebP 栅格 MBTiles（自动兼容 TMS/XYZ），不支持 PBF/MVT 矢量包；本应用不提供在线一键下载或抓取第三方地图服务。")
        }
    }

    private func packRow(_ pack: LocalMBTilesPack) -> some View {
        let isSelected = (customStore.selectedMBTilesPackId == pack.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Button {
                    customStore.selectMBTilesPack(id: pack.id)
                    if customStore.mapTileProvider != .localMBTiles {
                        customStore.mapTileProvider = .localMBTiles
                    }
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? .green : .secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(pack.displayName)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(formatBytes(pack.fileSizeBytes))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text("\(pack.format.displayName) · \(pack.scheme.rawValue.uppercased()) · \(pack.zoomRangeSummary) · \(pack.tileCount) 瓦片")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let bounds = pack.bounds {
                        Text("覆盖范围：\(bounds.summaryText)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 10) {
                Menu {
                    ForEach(MBTilesCoordinateSystem.allCases, id: \.self) { crs in
                        Button {
                            customStore.updateMBTilesPackCRS(packId: pack.id, crs: crs)
                        } label: {
                            if pack.coordinateSystem == crs {
                                Label(crs.title, systemImage: "checkmark")
                            } else {
                                Text(crs.title)
                            }
                        }
                    }
                } label: {
                    Label("坐标系：\(pack.coordinateSystem.shortTitle)", systemImage: "globe.asia.australia")
                        .font(.caption2.weight(.medium))
                }

                Spacer()

                Button(role: .destructive) {
                    packPendingDelete = pack
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 4. 沿途本地走廊预热状态

    private var corridorWarmupSection: some View {
        let st = customStore.offlineCorridorWarmupStatus
        return Section {
            HStack {
                Text("预热状态")
                Spacer()
                Text(warmupPhaseTitle(st.phase))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(st.phase == .warming ? .blue : (st.hasMissingCoverage ? .orange : .secondary))
            }

            if st.totalCorridorCells > 0 {
                ProgressView(value: st.progress, total: 1.0)
                HStack {
                    Text("窗口 \(st.processedCells)/\(st.totalCorridorCells) 格")
                    Spacer()
                    Text("完整 \(st.warmedHitCells) · 部分缺图 \(st.partialCoverageCells) · 复用 \(st.skippedAlreadyCachedCells) · 缺图 \(st.missingCoverageCells)")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack {
                Text("沿途预热缓存")
                Spacer()
                Text("\(st.cachedEntryCount) 格（约 \(formatBytes(st.estimatedCacheBytes))）")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let missing = st.lastMissingReason, !missing.isEmpty {
                Label(missing, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if st.phase == .warming {
                Button(role: .destructive) {
                    customStore.cancelOfflineCorridorWarmupByUser()
                } label: {
                    Label("取消沿途预热", systemImage: "stop.circle")
                        .font(.caption.weight(.semibold))
                }
            }
        } header: {
            Text("沿途本地预热（仅本地 MBTiles）")
        } footer: {
            Text("路线规划或偏航重算后，仅针对已选中的本地 MBTiles 离线包做低优先级沿途解码预热；实时投屏请求无条件优先，绝不阻塞骑行。")
        }
    }

    // MARK: - 5. 离线底图与离线导航边界声明

    private var disclaimerSection: some View {
        Section("使用边界说明") {
            Label(
                MapTileProviderOfflineCapability.standardOfflineNavDisclaimer,
                systemImage: "map.circle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func warmupPhaseTitle(_ phase: OfflineCorridorWarmupStatus.Phase) -> String {
        switch phase {
        case .idle: return "空闲"
        case .warming: return "后台预热中"
        case .completed: return "已完成"
        case .cancelled: return "已取消"
        case .noActivePack: return "未选离线包"
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
#endif
