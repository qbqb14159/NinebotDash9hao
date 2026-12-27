// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import Foundation
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Mandatory read-only backup inspection & conflict-resolution restore sheet.
/// - Opening this view ONLY calls `BackupRestorePreviewEngine.inspectBackup` (zero writes).
/// - Default restore plan is `.defaultSafe`: only imports `newItems`; skips duplicates, conflicts, and locally deleted items.
struct BackupRestorePreviewView: View {
    let fileURL: URL
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject var extStore: RideV3ExtensionStore
    var activeSyncScopeId: String?
    var onRestoreCompleted: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var isInspecting = true
    @State private var inspectError: String?
    @State private var previewReport: BackupRestorePreviewReport?

    @State private var decisionsByTripId: [String: BackupConflictDecision] = [:]
    @State private var importDeletedTombstones = true
    @State private var showNewItemsList = false

    @State private var isRestoring = false
    @State private var restoreProgress: BackupRestoreProgress?
    @State private var executionReport: BackupRestoreExecutionReport?

    private static let dateTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy/MM/dd HH:mm"
        return df
    }()

    private static let dateOnlyFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy/MM/dd"
        return df
    }()

    private static let byteFormatter: ByteCountFormatter = {
        let bf = ByteCountFormatter()
        bf.allowedUnits = [.useKB, .useMB, .useGB]
        bf.countStyle = .file
        return bf
    }()

    var body: some View {
        NavigationStack {
            Group {
                if isInspecting {
                    inspectingView
                } else if let err = inspectError {
                    inspectFailureView(err)
                } else if let execReport = executionReport {
                    executionResultView(execReport)
                } else if let report = previewReport {
                    previewContentView(report)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("备份恢复预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(executionReport == nil ? "取消" : "关闭") {
                        dismiss()
                    }
                    .disabled(isRestoring)
                }
            }
            .task(id: fileURL) {
                await runInspection()
            }
        }
    }

    // MARK: - Loading / Error States

    private var inspectingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("正在只读扫描备份文件…")
                .font(.headline)
            Text("当前仅解析校验并比对本地记录，不会写入或修改任何数据。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inspectFailureView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 38))
                .foregroundStyle(.orange)
            Text("无法解析备份文件")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("关闭") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Main Preview Content

    private func previewContentView(_ report: BackupRestorePreviewReport) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                if !report.isVersionSupported {
                    unsupportedVersionBanner(report)
                }

                if !report.associatedDataWarnings.isEmpty {
                    associatedDataWarningsBanner(report.associatedDataWarnings)
                }

                metadataCard(report)
                categorySummaryCard(report)
                strategyBarCard(report)

                if !report.idConflictItems.isEmpty {
                    conflictItemsSection(report.idConflictItems)
                }

                if !report.suspectedDuplicateItems.isEmpty {
                    suspectedDuplicateSection(report.suspectedDuplicateItems)
                }

                if !report.deletedLocallyItems.isEmpty {
                    deletedLocallySection(report.deletedLocallyItems)
                }

                if !report.corruptedOrUnsupportedItems.isEmpty {
                    corruptedSection(report.corruptedOrUnsupportedItems)
                }

                if !report.newItems.isEmpty {
                    newItemsSection(report.newItems)
                }

                if isRestoring {
                    restoringProgressCard
                } else {
                    restoreActionCard(report)
                }
            }
            .padding(16)
        }
    }

    private func unsupportedVersionBanner(_ report: BackupRestorePreviewReport) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text("不支持的备份版本")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                Text("检测到备份版本 v\(report.bundleVersion ?? 0)，高于当前应用支持的最高版本 v\(ExtendedTripBackupBundle.maxSupportedBundleVersion)。为避免损坏本地数据，已禁止执行恢复。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func associatedDataWarningsBanner(_ warnings: [String]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text("关联数据读取提醒（\(warnings.count) 项）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                ForEach(Array(warnings.prefix(8).enumerated()), id: \.offset) { _, msg in
                    Text("• \(msg)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if warnings.count > 8 {
                    Text("其余 \(warnings.count - 8) 项已省略…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func metadataCard(_ report: BackupRestorePreviewReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("备份文件概览", systemImage: "doc.zipper")
                    .font(.headline)
                Spacer()
                Text(formatLabel(report.detectedFormat))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
            }

            VStack(spacing: 6) {
                metaRow("文件名", fileURL.lastPathComponent)
                if let ver = report.bundleVersion {
                    metaRow("备份格式版本", "v\(ver)")
                }
                if let exportedAt = report.exportedAt {
                    metaRow("导出时间", Self.dateTimeFormatter.string(from: Date(timeIntervalSince1970: exportedAt)))
                }
                if let platform = report.sourcePlatform, !platform.isEmpty {
                    metaRow("来源平台", platform.uppercased())
                }
                metaRow("备份总行程", "\(report.totalTripCount) 条")
                if let start = report.dateRangeStart, let end = report.dateRangeEnd {
                    let startStr = Self.dateOnlyFormatter.string(from: Date(timeIntervalSince1970: start))
                    let endStr = Self.dateOnlyFormatter.string(from: Date(timeIntervalSince1970: end))
                    metaRow("时间范围", startStr == endStr ? startStr : "\(startStr) – \(endStr)")
                }
                metaRow("总里程", String(format: "%.2f km", report.totalDistanceMeters / 1000.0))
                if !report.vehicleProfilesInBackup.isEmpty {
                    metaRow("独立车辆档案", "\(report.vehicleProfilesInBackup.count) 个")
                }
                metaRow(
                    "预计新增占用",
                    Self.byteFormatter.string(fromByteCount: Int64(max(0, report.estimatedAdditionalStorageBytes)))
                )
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func metaRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
        }
    }

    private func categorySummaryCard(_ report: BackupRestorePreviewReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("分类比对结果", systemImage: "square.grid.2x2")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                statTile("可新增", count: report.newItems.count, color: .green)
                statTile("完全重复", count: report.exactDuplicateItems.count, color: .secondary)
                statTile("内容冲突", count: report.idConflictItems.count, color: .orange)
                statTile("疑似重复", count: report.suspectedDuplicateItems.count, color: .yellow)
                statTile("本地已删除", count: report.deletedLocallyItems.count, color: .purple)
                statTile("损坏/不支持", count: report.corruptedOrUnsupportedItems.count, color: .red)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func statTile(_ title: String, count: Int, color: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(count)")
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(count > 0 ? color : .secondary)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func strategyBarCard(_ report: BackupRestorePreviewReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("恢复策略（默认安全模式）", systemImage: "shield.checkered")
                .font(.headline)

            Text("默认安全模式仅对「可新增」行程执行只增不覆写导入（importAsNewOnly）；若预览后本地状态发生变化，绝不会静默覆盖现有记录。完全重复、ID 内容冲突、疑似重复与本地已删除条目均默认跳过。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("恢复安全默认") {
                    decisionsByTripId.removeAll()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)

                if !report.idConflictItems.isEmpty || !report.suspectedDuplicateItems.isEmpty {
                    Button("冲突/疑似重复全部另存副本") {
                        for item in report.idConflictItems + report.suspectedDuplicateItems {
                            decisionsByTripId[item.id] = .importAsNewCopy
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }

            if !report.deletedSessionIdsInBackup.isEmpty {
                Toggle("同步备份中的删除墓碑记录（\(report.deletedSessionIdsInBackup.count) 条）", isOn: $importDeletedTombstones)
                    .font(.caption)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Conflict / Suspected / Deleted / Corrupted Sections

    private func conflictItemsSection(_ items: [BackupPreviewItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("ID 内容冲突（\(items.count) 条）", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("以下行程与本地同 ID 记录存在内容差异，请逐条选择处理方式：")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 8) {
                    itemHeaderRow(item, badge: "冲突", badgeColor: .orange)
                    if let diff = item.comparisonDiff {
                        diffComparisonBox(diff)
                    }
                    Picker("处理方式", selection: decisionBinding(for: item.id, defaultDecision: .skip)) {
                        Text("跳过（保留本地）").tag(BackupConflictDecision.skip)
                        Text("覆盖本地").tag(BackupConflictDecision.overwriteLocal)
                        Text("另存新副本").tag(BackupConflictDecision.importAsNewCopy)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func suspectedDuplicateSection(_ items: [BackupPreviewItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("疑似重复（\(items.count) 条）", systemImage: "doc.on.doc")
                .font(.headline)
                .foregroundStyle(.yellow)
            Text("不同 ID 但起止时间与里程高度接近，默认跳过，绝不静默合并：")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 8) {
                    itemHeaderRow(item, badge: "疑似重复", badgeColor: .yellow)
                    if let diff = item.comparisonDiff {
                        diffComparisonBox(diff)
                    }
                    Picker("处理方式", selection: decisionBinding(for: item.id, defaultDecision: .skip)) {
                        Text("跳过").tag(BackupConflictDecision.skip)
                        Text("仍作为新副本导入").tag(BackupConflictDecision.importAsNewCopy)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func deletedLocallySection(_ items: [BackupPreviewItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("本地已删除（\(items.count) 条）", systemImage: "trash.slash")
                .font(.headline)
                .foregroundStyle(.purple)
            Text("以下行程曾在本地删除（命中墓碑记录），默认保持删除状态。从已删除记录恢复将生成新记录副本，避免与云端删除记录冲突：")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 8) {
                    itemHeaderRow(item, badge: "已删除", badgeColor: .purple)
                    Picker("处理方式", selection: decisionBinding(for: item.id, defaultDecision: .skip)) {
                        Text("跳过（保持已删除）").tag(BackupConflictDecision.skip)
                        Text("作为新副本恢复").tag(BackupConflictDecision.restoreIgnoringLocalDeletion)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func corruptedSection(_ items: [BackupPreviewItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("损坏或不支持条目（\(items.count) 条，将自动跳过）", systemImage: "exclamationmark.circle")
                .font(.headline)
                .foregroundStyle(.red)

            ForEach(items.prefix(20)) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text("#\(item.indexInBackup + 1) · \(item.id)")
                        .font(.caption.weight(.semibold))
                    if let reason = item.reason {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            if items.count > 20 {
                Text("其余 \(items.count - 20) 条已省略…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func newItemsSection(_ items: [BackupPreviewItem]) -> some View {
        DisclosureGroup(isExpanded: $showNewItemsList) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items.prefix(20)) { item in
                    itemHeaderRow(item, badge: "新增", badgeColor: .green)
                    Divider()
                }
                if items.count > 20 {
                    Text("共 \(items.count) 条可新增行程（已展示前 20 条）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 6)
        } label: {
            Label("可新增行程（\(items.count) 条）", systemImage: "plus.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
        }
        .padding(14)
        .customNativeCard()
    }

    private func itemHeaderRow(_ item: BackupPreviewItem, badge: String, badgeColor: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let trip = item.trip {
                    let s = trip.summary
                    Text(Self.dateTimeFormatter.string(from: Date(timeIntervalSince1970: s.startedAt)))
                        .font(.subheadline.weight(.semibold))
                    Text(String(format: "%.2f km · %@ · %d 轨迹点", s.distanceMeters / 1000.0, formatDuration(s.durationSec), trip.trackPoints.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("条目 #\(item.indexInBackup + 1)")
                        .font(.subheadline.weight(.semibold))
                }
                if !item.manualMarkers.isEmpty {
                    Text("附带 \(item.manualMarkers.count) 个手动打点")
                        .font(.caption2)
                        .foregroundStyle(.cyan)
                }
            }
            Spacer()
            Text(badge)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(badgeColor.opacity(0.15), in: Capsule())
                .foregroundStyle(badgeColor)
        }
    }

    private func diffComparisonBox(_ diff: BackupItemComparisonDiff) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("项目")
                    .frame(width: 58, alignment: .leading)
                Text("本地记录")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("备份文件")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)

            diffRow(
                "时间",
                local: Self.dateTimeFormatter.string(from: Date(timeIntervalSince1970: diff.localStartedAt)),
                backup: Self.dateTimeFormatter.string(from: Date(timeIntervalSince1970: diff.backupStartedAt))
            )
            diffRow(
                "里程",
                local: String(format: "%.2f km", diff.localDistanceMeters / 1000.0),
                backup: String(format: "%.2f km", diff.backupDistanceMeters / 1000.0)
            )
            diffRow(
                "时长",
                local: formatDuration(diff.localDurationSec),
                backup: formatDuration(diff.backupDurationSec)
            )
            diffRow(
                "轨迹点",
                local: "\(diff.localTrackPointCount)",
                backup: "\(diff.backupTrackPointCount)"
            )
            if diff.localNote != nil || diff.backupNote != nil {
                diffRow(
                    "备注",
                    local: diff.localNote?.isEmpty == false ? diff.localNote! : "无",
                    backup: diff.backupNote?.isEmpty == false ? diff.backupNote! : "无"
                )
            }
            if !diff.localTags.isEmpty || !diff.backupTags.isEmpty {
                diffRow(
                    "标签",
                    local: diff.localTags.isEmpty ? "无" : diff.localTags.joined(separator: "、"),
                    backup: diff.backupTags.isEmpty ? "无" : diff.backupTags.joined(separator: "、")
                )
            }
            if diff.localVehicleProfileSummary != nil || diff.backupVehicleProfileSummary != nil {
                diffRow(
                    "车型",
                    local: diff.localVehicleProfileSummary ?? "无",
                    backup: diff.backupVehicleProfileSummary ?? "无"
                )
            }
            if diff.localMarkerCount > 0 || diff.backupMarkerCount > 0 {
                diffRow(
                    "打点",
                    local: "\(diff.localMarkerCount) 个",
                    backup: "\(diff.backupMarkerCount) 个"
                )
            }

            if !diff.diffSummary.isEmpty {
                Text("差异摘要：\(diff.diffSummary.joined(separator: "；"))")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.top, 2)
            }
        }
        .padding(8)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func diffRow(_ label: String, local: String, backup: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            Text(local)
                .font(.caption2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(backup)
                .font(.caption2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Action & Progress Cards

    private var restoringProgressCard: some View {
        VStack(spacing: 10) {
            ProgressView(value: restoreProgress?.fractionCompleted ?? 0.0)
                .progressViewStyle(.linear)
            HStack {
                Text("正在执行事务性恢复…")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let p = restoreProgress {
                    Text("\(p.completedItems) / \(p.totalItems)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Text("恢复过程中已自动快照备份，如遇磁盘不足或写入异常将自动回滚。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .customNativeCard()
    }

    private func restoreActionCard(_ report: BackupRestorePreviewReport) -> some View {
        let plannedCount = plannedWriteCount(for: report)
        let hasProfiles = !report.vehicleProfilesInBackup.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            Text(
                plannedCount > 0
                    ? "本次将写入 \(plannedCount) 条行程记录，其余重复/冲突项按您的选择跳过。"
                    : (hasProfiles ? "当前无新增行程，但可恢复 \(report.vehicleProfilesInBackup.count) 个独立车辆档案。" : "当前策略下没有需要写入的新行程或冲突覆盖项。")
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            Button {
                startRestore(report)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc.fill")
                    Text(plannedCount > 0 ? "开始恢复（\(plannedCount) 条）" : "恢复车辆档案（\(report.vehicleProfilesInBackup.count) 个）")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!report.isVersionSupported || (plannedCount == 0 && !hasProfiles))
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Execution Result View

    private func executionResultView(_ result: BackupRestoreExecutionReport) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 8) {
                    Image(systemName: resultStatusIcon(result))
                        .font(.system(size: 42))
                        .foregroundStyle(resultStatusColor(result))
                    Text(resultStatusTitle(result))
                        .font(.title3.weight(.bold))
                    if let subtitle = resultStatusSubtitle(result) {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.vertical, 12)

                VStack(spacing: 6) {
                    metaRow("新增导入", "\(result.importedCount) 条")
                    metaRow("覆盖本地", "\(result.overwrittenCount) 条")
                    metaRow("另存新副本", "\(result.importedAsCopyCount) 条")
                    if result.restoredVehicleProfileCount > 0 {
                        metaRow("恢复车辆档案", "\(result.restoredVehicleProfileCount) 个")
                    }
                    metaRow("跳过重复", "\(result.skippedDuplicateCount) 条")
                    metaRow("跳过冲突", "\(result.skippedConflictCount) 条")
                    metaRow("跳过已删除", "\(result.skippedDeletedCount) 条")
                    metaRow("失败条目", "\(result.failedCount) 条")
                }
                .padding(14)
                .customNativeCard()

                if !result.errors.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("错误详情")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                        ForEach(Array(result.errors.prefix(10).enumerated()), id: \.offset) { _, msg in
                            Text("• \(msg)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .customNativeCard()
                }

                Button("完成") {
                    dismiss()
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
    }

    // MARK: - Helpers & Async Operations

    private func decisionBinding(for tripId: String, defaultDecision: BackupConflictDecision) -> Binding<BackupConflictDecision> {
        Binding(
            get: { decisionsByTripId[tripId] ?? defaultDecision },
            set: { decisionsByTripId[tripId] = $0 }
        )
    }

    private func resultStatusIcon(_ result: BackupRestoreExecutionReport) -> String {
        if result.rollbackIncomplete {
            return "exclamationmark.octagon.fill"
        }
        if result.rolledBack {
            return "arrow.uturn.backward.circle.fill"
        }
        return result.failedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }

    private func resultStatusColor(_ result: BackupRestoreExecutionReport) -> Color {
        if result.rollbackIncomplete {
            return .red
        }
        if result.rolledBack {
            return .orange
        }
        return result.failedCount > 0 ? .orange : .green
    }

    private func resultStatusTitle(_ result: BackupRestoreExecutionReport) -> String {
        if result.rollbackIncomplete {
            return "恢复回滚未完全完成"
        }
        if result.rolledBack {
            return "恢复已中断并自动回滚"
        }
        return "备份恢复完成"
    }

    private func resultStatusSubtitle(_ result: BackupRestoreExecutionReport) -> String? {
        if result.rollbackIncomplete {
            return "写入异常后回滚过程中部分文件未能立即清理。事务目录已完整保留在本地磁盘，下次启动应用时将自动重试回滚清理，请勿手动删除数据目录。"
        }
        if result.rolledBack {
            return "写入过程中遇到 I/O 异常，所有本地记录已干净回滚至恢复前状态，未产生半损坏数据。"
        }
        if result.committedDirCleanupPending {
            return "恢复已正式提交完成，但临时事务目录将在下次启动时自动清理，无需重复操作。"
        }
        if result.failedCount > 0 {
            return "部分条目恢复失败，其余有效条目已写入完成，请查看下方错误详情。"
        }
        return nil
    }

    private func plannedWriteCount(for report: BackupRestorePreviewReport) -> Int {
        var count = 0
        for item in report.newItems {
            let d = decisionsByTripId[item.id] ?? .importAsNewOnly
            switch d {
            case .importAsNewOnly, .overwriteLocal, .importAsNewCopy, .restoreIgnoringLocalDeletion:
                count += 1
            case .skip:
                break
            }
        }
        for item in report.idConflictItems {
            let d = decisionsByTripId[item.id] ?? .skip
            switch d {
            case .overwriteLocal, .importAsNewCopy:
                count += 1
            case .skip, .importAsNewOnly, .restoreIgnoringLocalDeletion:
                break
            }
        }
        for item in report.suspectedDuplicateItems {
            let d = decisionsByTripId[item.id] ?? .skip
            switch d {
            case .importAsNewCopy:
                count += 1
            case .skip, .importAsNewOnly, .overwriteLocal, .restoreIgnoringLocalDeletion:
                break
            }
        }
        for item in report.deletedLocallyItems {
            let d = decisionsByTripId[item.id] ?? .skip
            switch d {
            case .restoreIgnoringLocalDeletion:
                count += 1
            case .skip, .importAsNewOnly, .overwriteLocal, .importAsNewCopy:
                break
            }
        }
        return count
    }

    private func runInspection() async {
        isInspecting = true
        inspectError = nil
        let targetURL = fileURL
        let scopeId = activeSyncScopeId
        let sidecar = extStore.sidecarStore
        let outbox = TripSyncOutboxStore(
            storageDirectory: TripRecorderStore.shared.directoryURL,
            fileSystem: TripRecorderStore.shared.underlyingFileSystem
        )

        let report: BackupRestorePreviewReport = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let accessed = targetURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed { targetURL.stopAccessingSecurityScopedResource() }
                }
                let result = BackupRestorePreviewEngine.inspectBackup(
                    fileURL: targetURL,
                    against: TripRecorderStore.shared,
                    sidecarStore: sidecar,
                    manualMarkerStore: TripManualMarkerStore.shared,
                    outboxStore: outbox,
                    activeSyncScopeId: scopeId
                )
                cont.resume(returning: result)
            }
        }

        await MainActor.run {
            self.previewReport = report
            self.isInspecting = false
        }
    }

    private func startRestore(_ report: BackupRestorePreviewReport) {
        guard !isRestoring else { return }
        isRestoring = true
        restoreProgress = BackupRestoreProgress(completedItems: 0, totalItems: report.allItems.count, currentTripId: nil)

        let plan = BackupRestorePlan(
            decisionsByTripId: decisionsByTripId,
            importDeletedTombstones: importDeletedTombstones
        )
        let sidecar = extStore.sidecarStore
        let scopeId = activeSyncScopeId

        DispatchQueue.global(qos: .userInitiated).async {
            let execReport = BackupRestorePreviewEngine.executeRestore(
                preview: report,
                plan: plan,
                into: TripRecorderStore.shared,
                sidecarStore: sidecar,
                manualMarkerStore: TripManualMarkerStore.shared,
                vehicleProfileStore: VehicleProfileRegistryStore.shared,
                outboxStore: TripCloudFolderManager.sharedOutboxStore,
                activeSyncScopeId: scopeId,
                syncGate: BackupRestoreSyncGate.shared,
                onProgress: { progress in
                    DispatchQueue.main.async {
                        self.restoreProgress = progress
                    }
                }
            )
            DispatchQueue.main.async {
                self.isRestoring = false
                self.executionReport = execReport
                if execReport.rollbackIncomplete {
                    let detail = execReport.errors.last ?? "存在未完成回滚的恢复事务"
                    self.customStore.markBackupRestoreRollbackIncomplete(detail: detail)
                }
                self.customStore.reloadRecordedTrips()
                self.extStore.reloadMetadataFromSidecarStore()
                self.customStore.bumpManualMarkersRevision()
                self.onRestoreCompleted()
            }
        }
    }

    private func formatLabel(_ raw: String) -> String {
        switch raw {
        case "extended_bundle_v2": return "完整备份包 v2"
        case "backup_bundle": return "完整备份包"
        case "trip_backup_bundle_v1": return "行程备份包 v1"
        case "single_trip_json", "single_trip": return "单行程 JSON"
        case "gpx": return "GPX 轨迹"
        case "csv": return "CSV 轨迹"
        default: return raw
        }
    }

    private func formatDuration(_ sec: TimeInterval) -> String {
        let total = max(0, Int(sec.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%dh %02dm", h, m) }
        if m > 0 { return String(format: "%dm %02ds", m, s) }
        return "\(s)s"
    }
}
#endif
