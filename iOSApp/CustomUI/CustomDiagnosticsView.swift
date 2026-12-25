// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI
import UIKit

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 定制模块专属诊断日志面板（与原版日志并列分段切换，共享隐私脱敏开关与导出分享）。
struct CustomDiagnosticsView: View {
    enum LogSegment: String, CaseIterable, Identifiable {
        case custom = "定制诊断"
        case upstream = "原版日志"

        var id: String { rawValue }
    }

    @ObservedObject var controller: DashboardController
    @Binding var exportedShareItem: CustomShareableURL?

    @State private var selectedSegment: LogSegment = .custom
    @State private var selectedModule: CustomDiagModule? = nil
    @State private var isDebugMode: Bool = (CustomDiagnosticLogStore.shared.minLevel == .debug)
    @State private var events: [CustomDiagEvent] = []
    @State private var diskUsageBytes: Int64 = 0
    @State private var droppedDebugCount: Int64 = 0
    @State private var copiedHint: Bool = false
    @State private var isExportingZip: Bool = false
    @State private var isClearing: Bool = false
    @State private var isRefreshing: Bool = false

    private let refreshTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("日志来源", selection: $selectedSegment) {
                ForEach(LogSegment.allCases) { seg in
                    Text(seg.rawValue).tag(seg)
                }
            }
            .pickerStyle(.segmented)

            Toggle(isOn: $controller.redactDiagnosticLogs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("隐私脱敏（默认开启）")
                    Text(controller.redactDiagnosticLogs
                         ? "自动隐藏 SN / MAC / 路径 / 书签 / 坐标，方便直接提交反馈"
                         : "已关闭脱敏，请勿直接公开分享或提交")
                        .font(.caption2)
                        .foregroundStyle(controller.redactDiagnosticLogs ? Color.secondary : Color.orange)
                }
            }

            if selectedSegment == .custom {
                customDiagnosticsBody
            } else {
                upstreamDiagnosticsBody
            }
        }
        .onAppear {
            refreshCustomDiagnostics()
        }
        .onReceive(refreshTimer) { _ in
            if selectedSegment == .custom {
                refreshCustomDiagnostics()
            }
        }
        .onChange(of: selectedModule) { _ in
            refreshCustomDiagnostics()
        }
        .onChange(of: controller.redactDiagnosticLogs) { _ in
            refreshCustomDiagnostics()
        }
    }

    @ViewBuilder
    private var customDiagnosticsBody: some View {
        Toggle(isOn: Binding(
            get: { isDebugMode },
            set: { newValue in
                isDebugMode = newValue
                CustomDiagnosticLogStore.shared.setMinLevel(newValue ? .debug : .info)
                refreshCustomDiagnostics()
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("详细 DEBUG 模式（24h 自动复位）")
                Text(debugModeSubtitle)
                    .font(.caption2)
                    .foregroundStyle(isDebugMode ? Color.orange : Color.secondary)
            }
        }

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                moduleFilterChip(title: "全部", module: nil)
                ForEach(CustomDiagModule.allCases) { mod in
                    moduleFilterChip(title: mod.rawValue, module: mod)
                }
            }
            .padding(.vertical, 2)
        }

        HStack(spacing: 10) {
            Button {
                guard exportedShareItem == nil, !isExportingZip else { return }
                isExportingZip = true
                Task {
                    let url = await controller.exportCustomDiagnosticZipURLAsync(includeUpstream: true)
                    await MainActor.run {
                        isExportingZip = false
                        if let url {
                            exportedShareItem = CustomShareableURL(url: url)
                        }
                        refreshCustomDiagnostics()
                    }
                }
            } label: {
                Label(isExportingZip ? "打包中…" : "导出 ZIP", systemImage: "archivebox")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .disabled(isExportingZip)
            .buttonStyle(.borderedProminent)

            Button {
                Task {
                    let text = await controller.exportCustomDiagnosticReadableTextAsync()
                    await MainActor.run {
                        UIPasteboard.general.string = text
                        triggerCopiedHint()
                    }
                }
            } label: {
                Label(copiedHint ? "已复制" : "复制文本", systemImage: "doc.on.doc")
                    .font(.subheadline)
            }
            .buttonStyle(.bordered)

            Button(role: .destructive) {
                guard !isClearing else { return }
                isClearing = true
                Task.detached(priority: .userInitiated) {
                    CustomDiagnosticLogStore.shared.clearAll()
                    await MainActor.run {
                        isClearing = false
                        refreshCustomDiagnostics()
                    }
                }
            } label: {
                Label("清空", systemImage: "trash")
                    .font(.subheadline)
            }
            .disabled(isClearing)
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 2)

        HStack(spacing: 8) {
            Text("内存预览 \(events.count) 条 · 磁盘 \(formattedDiskKB)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            if droppedDebugCount > 0 {
                Text("· 已限流 DEBUG \(droppedDebugCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.orange)
            }
            Spacer()
        }

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if events.isEmpty {
                        Text("暂无定制模块诊断事件")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    ForEach(events) { ev in
                        Text(ev.formattedReadableLine(redacted: controller.redactDiagnosticLogs))
                            .font(.caption2.monospaced())
                            .foregroundStyle(colorForLevel(ev.lvl))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(ev.id)
                    }
                }
            }
            .frame(height: 220)
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onAppear {
                if let last = events.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
            .onChange(of: events.last?.id) { lastId in
                if let lastId {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(lastId, anchor: .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var upstreamDiagnosticsBody: some View {
        HStack(spacing: 10) {
            Button {
                guard exportedShareItem == nil,
                      let url = controller.exportDiagnosticFileURL() else { return }
                exportedShareItem = CustomShareableURL(url: url)
            } label: {
                Label("导出分享", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button {
                UIPasteboard.general.string = controller.exportDiagnosticText()
                triggerCopiedHint()
            } label: {
                Label(copiedHint ? "已复制" : "复制", systemImage: "doc.on.doc")
                    .font(.subheadline)
            }
            .buttonStyle(.bordered)

            Button(role: .destructive) {
                controller.clearLogs()
            } label: {
                Label("清空", systemImage: "trash")
                    .font(.subheadline)
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 2)

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if controller.logs.isEmpty {
                        Text("暂无诊断日志")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(controller.logs.enumerated()), id: \.offset) { idx, line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(idx)
                    }
                }
            }
            .frame(height: 200)
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onAppear {
                if !controller.logs.isEmpty {
                    proxy.scrollTo(controller.logs.count - 1, anchor: .bottom)
                }
            }
            .onChange(of: controller.logs.count) { count in
                if count > 0 {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(count - 1, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func moduleFilterChip(title: String, module: CustomDiagModule?) -> some View {
        let isSelected = (selectedModule == module)
        return Button {
            selectedModule = module
        } label: {
            Text(title)
                .font(.caption2.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? Color.accentColor : Color(.tertiarySystemFill))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var debugModeSubtitle: String {
        let store = CustomDiagnosticLogStore.shared
        guard isDebugMode else {
            return "当前：标准 INFO 模式（仅记录状态跃迁、异常与汇总）"
        }
        if let enabledAt = store.debugEnabledAtEpochSec {
            let remaining = max(0.0, store.debugTTLSeconds - (Date().timeIntervalSince1970 - enabledAt))
            let hours = Int(remaining / 3600.0)
            let mins = Int((remaining.truncatingRemainder(dividingBy: 3600.0)) / 60.0)
            return "详细 DEBUG 已开启，约 \(hours)h \(mins)m 后自动恢复 INFO"
        }
        return "详细 DEBUG 已开启（24h 后自动恢复 INFO）"
    }

    private var formattedDiskKB: String {
        String(format: "%.1f KB", Double(diskUsageBytes) / 1024.0)
    }

    private func colorForLevel(_ level: CustomDiagLevel) -> Color {
        switch level {
        case .error: return .red
        case .warn: return .orange
        case .info: return .primary
        case .debug: return .secondary
        }
    }

    private func triggerCopiedHint() {
        copiedHint = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedHint = false
        }
    }

    private func refreshCustomDiagnostics() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let moduleFilter = selectedModule
        let shouldRedact = controller.redactDiagnosticLogs
        Task.detached(priority: .utility) {
            let store = CustomDiagnosticLogStore.shared
            _ = store.checkAndExpireDebugTTLIfNeeded()
            let levelIsDebug = (store.minLevel == .debug)
            let fetchedEvents = store.recentEvents(
                module: moduleFilter,
                limit: 200,
                redacted: shouldRedact
            )
            let bytes = store.diskUsageBytes()
            let dropped = store.droppedDebugCount
            await MainActor.run {
                isDebugMode = levelIsDebug
                events = fetchedEvents
                diskUsageBytes = bytes
                droppedDebugCount = dropped
                isRefreshing = false
            }
        }
    }
}
#endif
