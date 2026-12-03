import NavHUDCore
import SwiftUI
import UIKit

/// 全链路诊断中心（iOS 原生 InsetGrouped 风格，完美支持浅色/深色模式）
struct DiagnosticCenterView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    @State private var snapshot = DiagnosticHealthSnapshot()
    @State private var findings: [DiagnosticFinding] = []
    @State private var entries: [DiagnosticEntry] = []

    @State private var selectedCategory: DiagnosticCategory? = nil
    @State private var onlyWarnAndError: Bool = false
    @State private var searchText: String = ""
    @State private var showHexSection: Bool = false

    @State private var copiedBanner: String? = nil
    @State private var reportFileURL: URL? = nil
    @State private var jsonFileURL: URL? = nil

    private static let entryTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    var body: some View {
        List {
            // 1. 导出工具区
            Section {
                HStack(spacing: 10) {
                    Button {
                        let md = coordinator.buildDiagnosticMarkdown()
                        UIPasteboard.general.string = md
                        showToast("已复制排障摘要（Markdown）")
                    } label: {
                        Label("复制摘要", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    if let reportFileURL {
                        ShareLink(item: reportFileURL, preview: SharePreview("九号骑行仪表g 诊断报告.txt")) {
                            Label("导出 TXT", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let jsonFileURL {
                        ShareLink(item: jsonFileURL, preview: SharePreview("九号骑行仪表g 原始日志.json")) {
                            Label("JSON", systemImage: "curlybraces")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)

                if let copiedBanner {
                    Label(copiedBanner, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                HStack {
                    Text("本地最多保留 1500 条 · 密钥与 SN 自动脱敏 · JSON 导出聚焦本次会话与遥测快照")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空", role: .destructive) {
                        coordinator.clearDiagnosticLogs()
                        reloadAll(refreshExports: true)
                        showToast("已清空本地诊断日志")
                    }
                    .font(.caption)
                }
            } header: {
                Text("导出诊断包 · v\(snapshot.appVersion) (Build \(snapshot.buildNumber))")
            }

            // 2. 智能健康体检结论
            Section("智能体检结论") {
                ForEach(findings) { item in
                    let col = severityColor(item.severity)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: severityIcon(item.severity))
                                .foregroundStyle(col)
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(item.category.rawValue)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(col.opacity(0.15), in: Capsule())
                                .foregroundStyle(col)
                        }
                        Text(item.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("建议：\(item.suggestedFix)")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(col.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .padding(.vertical, 3)
                }
            }

            // 3. 实时协议与传感器探针
            Section("实时协议与传感器探针") {
                LabeledContent("九号投屏链路") {
                    Text(snapshot.instrumentConnected
                        ? String(
                            format: "%.1f/%d FPS · 编码 %.1fms · RTT %@ · L%d %dk",
                            snapshot.actualFPS,
                            snapshot.targetFPS,
                            snapshot.framePipelineMs,
                            snapshot.rttMilliseconds.map { "\($0)ms" } ?? "--",
                            snapshot.congestionLevel,
                            snapshot.effectiveBitrateKbps
                        )
                        : snapshot.castStatusText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(snapshot.portOccupiedWarning ? .red : .primary)
                }
                LabeledContent("Wi-Fi → 仪表 IP") {
                    Text("\(snapshot.localWiFiIP ?? "无") → \(snapshot.targetIP)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                LabeledContent("彦阳保护板 (BLE)") {
                    Text("\(snapshot.bmsPhase) · 收包 \(snapshot.bmsPacketsReceived) · CRC错 \(snapshot.bmsCRCErrorCount)")
                        .font(.caption.monospacedDigit())
                }
                LabeledContent("高德 Web 导航") {
                    Text("\(snapshot.amapKeyMasked) · 成功 \(snapshot.amapRequestSuccessCount) / 失败 \(snapshot.amapRequestFailCount)")
                        .font(.caption.monospacedDigit())
                }
                LabeledContent("速度融合 & 渲染") {
                    Text(String(
                        format: "%@ · τ=%.1fs · 颠簸 %.0f%% · %.1fms",
                        snapshot.locationAuthStatus,
                        snapshot.effectiveLagSec,
                        snapshot.bumpIntensity * 100,
                        snapshot.avgPreviewRenderMs
                    ))
                    .font(.caption.monospacedDigit())
                }
            }

            // 4. YYBMS 原始报文抓包
            if !snapshot.bmsRecentHexFrames.isEmpty {
                Section("YYBMS 最近原始报文抓包（\(snapshot.bmsRecentHexFrames.count) 帧）") {
                    DisclosureGroup(isExpanded: $showHexSection) {
                        ForEach(Array(snapshot.bmsRecentHexFrames.enumerated()), id: \.offset) { _, hex in
                            Text(hex)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        Button {
                            UIPasteboard.general.string = snapshot.bmsRecentHexFrames.joined(separator: "\n")
                            showToast("已复制最近 \(snapshot.bmsRecentHexFrames.count) 帧原始 HEX")
                        } label: {
                            Label("复制全部原始 HEX", systemImage: "doc.on.doc")
                                .font(.caption)
                        }
                    } label: {
                        Text("展开查看十六进制原始帧")
                            .font(.subheadline)
                    }
                }
            }

            // 5. 结构化事件时间线
            Section("结构化事件时间线（共 \(entries.count) 条）") {
                HStack(spacing: 8) {
                    TextField("筛选错误码、高德、RTT、CRC…", text: $searchText)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("仅异常", isOn: $onlyWarnAndError)
                        .labelsHidden()
                        .toggleStyle(.button)
                        .controlSize(.mini)
                    Text(onlyWarnAndError ? "仅异常" : "全部")
                        .font(.caption2)
                        .foregroundStyle(onlyWarnAndError ? .orange : .secondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        categoryChip(title: "全部", category: nil)
                        ForEach(DiagnosticCategory.allCases) { cat in
                            categoryChip(title: cat.rawValue, category: cat)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if entries.isEmpty {
                    Text("当前筛选条件下暂无日志记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entries.prefix(200)) { entry in
                        let lvColor = levelColor(entry.level)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(Self.entryTimeFormatter.string(from: entry.timestamp))
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Text(entry.level.rawValue)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(lvColor.opacity(0.16), in: Capsule())
                                    .foregroundStyle(lvColor)
                                Text(entry.category.shortTag)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.blue)
                                Text(entry.code)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.message)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                            if !entry.metadata.isEmpty {
                                Text(entry.metadata.keys.sorted().map { "\($0)=\(entry.metadata[$0] ?? "")" }.joined(separator: " · "))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("诊断日志与排障")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    reloadAll(refreshExports: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .onAppear {
            reloadAll(refreshExports: true)
        }
        .onChange(of: coordinator.diagnosticEntryCount) { _ in reloadAll(refreshExports: true) }
        .onChange(of: coordinator.castTelemetry.isCasting) { _ in reloadAll(refreshExports: true) }
        .onChange(of: selectedCategory) { _ in reloadEntriesOnly() }
        .onChange(of: onlyWarnAndError) { _ in reloadEntriesOnly() }
        .onChange(of: searchText) { _ in reloadEntriesOnly() }
    }

    private func categoryChip(title: String, category: DiagnosticCategory?) -> some View {
        let selected = selectedCategory == category
        return Button(title) {
            selectedCategory = category
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .tint(selected ? .blue : .secondary)
    }

    private func reloadAll(refreshExports: Bool) {
        snapshot = coordinator.currentHealthSnapshot()
        findings = DiagnosticDoctor.evaluate(snapshot: snapshot)
        reloadEntriesOnly()
        if refreshExports {
            reportFileURL = coordinator.exportDiagnosticReportURL()
            jsonFileURL = coordinator.exportDiagnosticJSONURL()
        }
    }

    private func reloadEntriesOnly() {
        entries = coordinator.diagnosticStore.filteredEntries(
            category: selectedCategory,
            minLevel: onlyWarnAndError ? .warn : .debug,
            searchText: searchText,
            newestFirst: true
        )
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            copiedBanner = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            withAnimation(.easeOut(duration: 0.25)) {
                if copiedBanner == text { copiedBanner = nil }
            }
        }
    }

    private func severityColor(_ severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .ok: return .green
        case .info: return .blue
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private func severityIcon(_ severity: DiagnosticSeverity) -> String {
        switch severity {
        case .ok: return "checkmark.seal.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "xmark.octagon.fill"
        }
    }

    private func levelColor(_ level: DiagnosticLevel) -> Color {
        switch level {
        case .debug: return .secondary
        case .info: return .blue
        case .warn: return .orange
        case .error: return .red
        }
    }
}
