// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI
import UIKit
import Combine

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 自有原生 4-Tab 根视图（仪表 / 骑行 / 导航 / 设置）：
/// - 仪表渲染与全部主题 100% 复用上游 NinebotDashCore
/// - 「设备连接」集中管理九号原车蓝牙与彦阳 BMS 电池蓝牙，通过仪表顶部状态胶囊与设置页首项进入（隐藏外接控制器，底层零删除，确保上游更新 0 冲突）
/// - 内置霍尔/GPS 速度校准弹窗与高清高德 / Apple Maps 切换
struct CustomRootView: View {
    // Keep controller ownership stable without forwarding telemetry to the entire TabView.
    @MainActor
    private final class RootState: ObservableObject {
        let controller = DashboardController()
        let objectWillChange = ObservableObjectPublisher()
        private var subscriptions = Set<AnyCancellable>()

        init() {
            controller.$pendingOpenNavigationSheet.removeDuplicates().dropFirst()
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &subscriptions)
            controller.$pendingImportedThemeNotice.removeDuplicates().dropFirst()
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &subscriptions)
            CustomFeatureStore.shared.$pendingCalibrationSuggestion.dropFirst()
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &subscriptions)
        }
    }

    @StateObject private var root = RootState()
    private var controller: DashboardController { root.controller }
    private let customStore = CustomFeatureStore.shared
    @AppStorage("custom.colorSchemePreference") private var colorSchemeRaw = CustomColorSchemePreference.system.rawValue
    @State private var selectedTab = 0
    @State private var dismissModalsToken = 0

    private var colorSchemePref: CustomColorSchemePreference {
        CustomColorSchemePreference(rawValue: colorSchemeRaw) ?? .system
    }

    private var calibrationAlertPresented: Binding<Bool> {
        Binding(
            get: { customStore.pendingCalibrationSuggestion != nil },
            set: { presented in
                if !presented, customStore.pendingCalibrationSuggestion != nil {
                    customStore.snoozeCalibrationSuggestion()
                }
            }
        )
    }

    var body: some View {
        Group {
            TabView(selection: $selectedTab) {
                CustomCockpitHomeView(
                    controller: controller,
                    customStore: customStore,
                    dismissModalsToken: dismissModalsToken
                )
                .tabItem {
                    Label("仪表", systemImage: "gauge.with.dots.needle.67percent")
                }
                .tag(0)

                NavigationStack {
                    TripHistoryView(customStore: customStore)
                }
                .tabItem {
                    Label("骑行", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                }
                .tag(1)

                CustomNavigationTabView(controller: controller, customStore: customStore)
                    .tabItem {
                        Label("导航", systemImage: "location.north.line.fill")
                    }
                    .tag(2)

                CustomSettingsTabView(
                    controller: controller,
                    customStore: customStore,
                    colorSchemeRaw: $colorSchemeRaw,
                    dismissModalsToken: dismissModalsToken
                )
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
                .tag(3)
            }
            .preferredColorScheme(colorSchemePref.swiftUIScheme)
            .onAppear {
                customStore.bind(controller: controller)
                if controller.bmsConfig.kind != .yanyang {
                    var next = controller.bmsConfig
                    next.kind = .yanyang
                    controller.updateBMSConfig(next)
                }
                if controller.pendingOpenNavigationSheet {
                    controller.pendingOpenNavigationSheet = false
                    dismissModalsToken &+= 1
                    selectedTab = 2
                }
            }
            .onChange(of: controller.pendingOpenNavigationSheet) { shouldOpen in
                if shouldOpen {
                    controller.pendingOpenNavigationSheet = false
                    dismissModalsToken &+= 1
                    selectedTab = 2
                }
            }
            .onOpenURL { url in
                let ext = url.pathExtension.lowercased()
                if url.isFileURL && (ext == "zip" || ext == "ndtheme") {
                    do {
                        let installed = try controller.importHotThemeFromLocalFileURL(url, activate: true)
                        controller.pendingImportedThemeNotice = "已成功导入并切换热加载主题「\(installed.manifest.name)」v\(installed.manifest.version)"
                    } catch {
                        controller.pendingImportedThemeNotice = "导入主题包失败：\(error.localizedDescription)"
                    }
                    return
                }
                controller.handleIncomingExternalURL(url)
            }
            .alert("建议校准霍尔车速倍率", isPresented: calibrationAlertPresented) {
                if let s = customStore.pendingCalibrationSuggestion {
                    Button("应用 \(s.formattedSuggestedMultiplier)×") {
                        customStore.applyCalibrationSuggestion()
                    }
                    Button("稍后提醒") {
                        customStore.snoozeCalibrationSuggestion()
                    }
                    Button("本次骑行忽略", role: .cancel) {
                        customStore.ignoreCalibrationSuggestion()
                    }
                }
            } message: {
                if let s = customStore.pendingCalibrationSuggestion {
                    Text(
                        "稳态巡航检测到 GPS 约 \(String(format: "%.1f", s.medianGPSKmh)) km/h，原始霍尔约 \(String(format: "%.1f", s.medianRawHallKmh)) km/h。\n建议将霍尔车速倍率由 \(String(format: "%.3f", s.currentMultiplier))× 调整为 \(s.formattedSuggestedMultiplier)×（显示 = 原始霍尔 × \(s.formattedSuggestedMultiplier)）。"
                    )
                }
            }
        }
        .alert(
            "热加载主题导入",
            isPresented: Binding(
                get: { controller.pendingImportedThemeNotice != nil },
                set: { if !$0 { controller.pendingImportedThemeNotice = nil } }
            )
        ) {
            Button("知道了", role: .cancel) { controller.pendingImportedThemeNotice = nil }
        } message: {
            Text(controller.pendingImportedThemeNotice ?? "")
        }
    }
}

// MARK: - 1. 仪表首页（原生分组白卡风格）

struct CustomCockpitHomeView: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore
    var dismissModalsToken: Int = 0
    @State private var showFullScreenHUD = false
    @State private var showThemeGallery = false
    @State private var showBLESettings = false
    @State private var showDeviceConnections = false
    @State private var confirmResetTrip = false
    @State private var draftPendingDiscard: RecoverableTripDraft?
    @State private var markerToastMessage: String? = nil
    @State private var markerToastSuccess: Bool = true
    @State private var markerToastTask: Task<Void, Never>? = nil

    private var previewAspectRatio: CGFloat {
        CGFloat(controller.dashboardModel.width) / CGFloat(max(1, controller.dashboardModel.height))
    }

    private var quickThemes: [AnyThemeDescriptor] {
        let all = controller.allThemeDescriptors
        let favs = all.filter { controller.isFavorite(id: $0.id) }
        if favs.count >= 4 {
            return Array(favs.prefix(8))
        }
        var result = favs
        let favIds = Set(favs.map(\.id))
        for desc in all where !favIds.contains(desc.id) {
            result.append(desc)
            if result.count >= 8 { break }
        }
        return result
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if controller.isStreamingToNinebot && controller.streamStats.unsupportedDashboardDetected {
                        unsupportedDashboardBanner
                    }

                    if controller.isStreamingToNinebot && controller.streamStats.portConflictDetected {
                        portConflictBanner
                    }

                    if customStore.tripPersistenceErrorBanner != nil || !customStore.pendingFailedTrips.isEmpty {
                        tripPersistenceErrorBannerView
                    }

                    if let draft = customStore.recoverableTripDrafts.first {
                        recoverableTripDraftBannerView(draft)
                    }

                    // 0. 顶部设备连接状态胶囊（原车蓝牙 + 彦阳 BMS）
                    deviceConnectionStatusCapsule

                    // 1. 实时仪表离屏渲染预览卡
                    hudPreviewCard

                    // 2. 仪表主题快捷切换栏 + 主题画廊入口
                    themeSelectorCard

                    // 3. 一键开始 / 停止投屏原生主按钮
                    castControlButton

                    // 4. 4 宫格状态与遥测总览
                    telemetryGridCard

                    // 5. 快捷驾驶控制分组卡
                    quickActionCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("仪表")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showDeviceConnections = true
                    } label: {
                        let anyConnected = controller.bleState.isConnected || controller.bmsState.isConnected
                        Image(systemName: anyConnected ? "antenna.radiowaves.left.and.right" : "dot.radiowaves.left.and.right")
                            .foregroundStyle(anyConnected ? .green : .secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFullScreenHUD = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                }
            }
            .fullScreenCover(isPresented: $showFullScreenHUD) {
                PhoneFullScreenDashboardView(controller: controller)
            }
            .sheet(isPresented: $showThemeGallery) {
                NavigationStack {
                    ThemeGalleryView(controller: controller, isActiveTab: true)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("完成") { showThemeGallery = false }
                                    .fontWeight(.semibold)
                            }
                        }
                }
            }
            .sheet(isPresented: $showBLESettings) {
                BLESettingsView(controller: controller, initialPage: .settings)
            }
            .sheet(isPresented: $showDeviceConnections) {
                NavigationStack {
                    CustomConnectContentView(
                        controller: controller,
                        customStore: customStore,
                        dismissModalsToken: dismissModalsToken
                    )
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showDeviceConnections = false }
                                .fontWeight(.semibold)
                        }
                    }
                }
            }
            .overlay(alignment: .top) {
                if let toast = markerToastMessage {
                    TripManualMarkerToastBanner(message: toast, isSuccess: markerToastSuccess)
                        .padding(.top, 8)
                }
            }
            .onChange(of: dismissModalsToken) { _ in
                showFullScreenHUD = false
                showThemeGallery = false
                showBLESettings = false
                showDeviceConnections = false
                confirmResetTrip = false
                draftPendingDiscard = nil
            }
            .confirmationDialog("清零本次行程？", isPresented: $confirmResetTrip, titleVisibility: .visible) {
                Button("清零", role: .destructive) {
                    customStore.archiveCurrentRideNow(reason: "reset_trip")
                    controller.resetTrip()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将重置本次骑行的里程、极速与功率峰值（满 100 米的骑行将自动保存至骑行记录）。")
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
    }

    private var unsupportedDashboardBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.title3)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("仪表尺寸与当前型号不匹配")
                    .font(.subheadline.weight(.semibold))
                Text(controller.streamStats.unsupportedDashboardMessage ?? "当前所选仪表型号与车机回应不一致，请切换到对应尺寸型号。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let suggested = controller.streamStats.suggestedDashboardModel {
                Button("切至 \(suggested.shortBadge)") {
                    controller.switchDashboardModel(suggested)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.75)
        )
    }

    private var portConflictBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("检测到投屏端口被占用")
                    .font(.subheadline.weight(.semibold))
                Text(controller.streamStats.portConflictMessage ?? "请上划彻底关闭后台官方「九号出行」App 后再重开投屏。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("重新接管") {
                controller.retryExclusivePortRebind()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.75)
        )
    }

    private var tripPersistenceErrorBannerView: some View {
        let firstPending = customStore.pendingFailedTrips.first
        let message = customStore.tripPersistenceErrorBanner
            ?? firstPending?.lastErrorMessage
            ?? "有未完成保存的骑行记录，请点击重试。"
        return HStack(spacing: 12) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.title3)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(firstPending != nil ? "行程保存失败（待重试 \(customStore.pendingFailedTrips.count) 趟）" : "行程存储提示")
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if let pending = firstPending {
                Button("立即重试") {
                    customStore.retryFailedTrip(sessionId: pending.id)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            } else {
                Button {
                    customStore.dismissPersistenceError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.75)
        )
    }

    private func recoverableTripDraftBannerView(_ draft: RecoverableTripDraft) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title3)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("发现上次未保存的骑行草稿")
                    .font(.subheadline.weight(.semibold))
                Text(String(
                    format: "%@ · %.2f km · %@",
                    TripHistoryView.formatDateHeader(draft.startedAt),
                    draft.distanceKm,
                    TripHistoryView.formatDuration(draft.durationSec)
                ))
                .font(.caption.monospacedDigit())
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
        .padding(14)
        .background(Color.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.blue.opacity(0.35), lineWidth: 0.75)
        )
    }

    private var deviceConnectionStatusCapsule: some View {
        let bleConnected = controller.bleState.isConnected
        let bmsConnected = controller.bmsState.isConnected
        let bmsLabel: String = {
            guard bmsConnected else { return "彦阳 BMS 未连" }
            if let soc = controller.bmsTelemetry.socPercent {
                return "彦阳 BMS \(soc)%"
            }
            return "彦阳 BMS 在线"
        }()

        return Button {
            showDeviceConnections = true
        } label: {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(bleConnected ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(bleConnected ? "原车蓝牙已连" : "原车蓝牙未连")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(bleConnected ? .primary : .secondary)
                        .lineLimit(1)
                }

                Divider()
                    .frame(height: 12)

                HStack(spacing: 6) {
                    Circle()
                        .fill(bmsConnected ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(bmsLabel)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(bmsConnected ? .primary : .secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    Text("设备连接")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.blue)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .customNativeCard(cornerRadius: 20)
        }
        .buttonStyle(.plain)
    }

    private func showMarkerToast(_ message: String, isSuccess: Bool) {
        markerToastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            markerToastMessage = message
            markerToastSuccess = isSuccess
        }
        markerToastTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) {
                    markerToastMessage = nil
                }
            }
        }
    }

    private var hudPreviewCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                CustomCardHeader(
                    title: "实时仪表预览",
                    systemImage: "display",
                    trailingText: controller.isStreamingToNinebot
                        ? String(format: "%.0f FPS · %.0f kbps", controller.streamStats.currentFps, controller.streamStats.currentKbps)
                        : controller.dashboardModel.displayName,
                    tint: controller.isStreamingToNinebot ? .green : .blue
                )
                LiveRideManualMarkerControl(
                    controller: controller,
                    customStore: customStore,
                    compactGlassStyle: false
                ) { msg, ok in
                    showMarkerToast(msg, isSuccess: ok)
                }
            }

            ZStack(alignment: .topLeading) {
                CustomDashboardPreviewCanvas(
                    store: controller.previewStore,
                    aspectRatio: previewAspectRatio
                )
                .onTapGesture { showFullScreenHUD = true }

                HStack(spacing: 6) {
                    Circle()
                        .fill(controller.isStreamingToNinebot ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(controller.isStreamingToNinebot ? controller.streamStats.statusText : "待机预览")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(8)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var themeSelectorCard: some View {
        VStack(spacing: 12) {
            HStack {
                CustomCardHeader(
                    title: "仪表主题",
                    systemImage: "paintbrush.fill",
                    tint: .indigo
                )
                Button {
                    customStore.dashboardLightModeEnabled.toggle()
                    controller.triggerTFTNaviThemeSyncNow()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: customStore.dashboardLightModeEnabled ? "sun.max.fill" : "moon.fill")
                            .font(.caption.weight(.semibold))
                        Text(customStore.dashboardLightModeEnabled ? "白底" : "黑底")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        customStore.dashboardLightModeEnabled ? Color.orange.opacity(0.18) : Color.secondary.opacity(0.14),
                        in: Capsule()
                    )
                    .foregroundStyle(customStore.dashboardLightModeEnabled ? .orange : .primary)
                }
                .buttonStyle(.plain)
                Button {
                    showThemeGallery = true
                } label: {
                    HStack(spacing: 3) {
                        Text("全部画廊")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickThemes) { desc in
                        let selected = controller.activeThemeSelection == desc.selection
                        Button {
                            controller.selectThemeSelection(desc.selection)
                        } label: {
                            HStack(spacing: 4) {
                                if desc.isHotLoaded {
                                    Image(systemName: "sparkles")
                                        .font(.caption2.weight(.semibold))
                                }
                                Text(desc.displayName)
                                    .font(.caption.weight(selected ? .semibold : .medium))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                selected ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var castControlButton: some View {
        Button {
            controller.toggleNinebotStreaming()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: controller.isStreamingToNinebot ? "stop.circle.fill" : "airplayvideo")
                    .font(.title3.weight(.semibold))
                Text(controller.isStreamingToNinebot ? "停止投屏" : "开始投屏到仪表")
                    .font(.headline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                controller.isStreamingToNinebot ? Color.red : Color.accentColor,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private var telemetryGridCard: some View {
        let speedText: String = {
            if let v = controller.bleTelemetry.speedKmh, controller.bleState.isConnected {
                let cal = dashboardDisplaySpeedKmh(v * customStore.hallSpeedMultiplier, maxScaleKmh: controller.maxScaleKmh)
                return String(format: "%.1f", cal)
            }
            return controller.isDemoMode ? "模拟中" : "--"
        }()

        let powerText: String = {
            if let p = controller.bleTelemetry.powerWatts, controller.bleState.isConnected {
                return "\(Int(p.rounded())) W"
            }
            return "--"
        }()

        let sourceTitle: String = {
            if controller.isDemoMode { return "模拟骑行" }
            if controller.bleState.isConnected && controller.preferBLETelemetry {
                return String(format: "原车霍尔 ×%.3f", customStore.hallSpeedMultiplier)
            }
            return "GPS + IMU"
        }()

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            metricTile(title: "当前车速", value: speedText, unit: "km/h", icon: "speedometer", tint: .blue)
            metricTile(title: "实时功率", value: powerText, unit: "", icon: "bolt.fill", tint: .orange)
            metricTile(title: "测速来源", value: sourceTitle, unit: "", icon: "location.fill", tint: .teal)
            metricTile(title: "底图源", value: customStore.mapTileProvider.shortTitle, unit: "", icon: "map.fill", tint: .indigo)
        }
    }

    private func metricTile(title: String, value: String, unit: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.headline.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .customNativeCard(cornerRadius: 14)
    }

    private var quickActionCard: some View {
        let is25Mode = controller.maxScaleKmh == 25.0
        let displayDelay = NitroBoostConfig.clampStrobeDelay(controller.nitroStrobeDelaySec)
        let strobeBadge: String = {
            if NitroBoostConfig.isInfiniteStrobeDelay(displayDelay) { return "仅爆闪 ∞" }
            if displayDelay <= 0.01 { return "0s 瞬入" }
            return String(format: "%.1fs", displayDelay)
        }()
        let strobePresets: [(label: String, value: Double)] = [
            ("0s 瞬入", 0.0),
            ("1.0s", 1.0),
            ("2.0s", 2.0),
            ("仅爆闪 ∞", NitroBoostConfig.infiniteStrobeDelaySec)
        ]

        return VStack(spacing: 12) {
            CustomCardHeader(title: "快捷控制", systemImage: "slider.horizontal.3", tint: .blue)

            Toggle(isOn: $controller.isDemoMode) {
                Label("模拟骑行预览", systemImage: "play.circle")
                    .font(.subheadline)
            }
            Divider()
            HStack(spacing: 10) {
                Label("25 码模式", systemImage: "speedometer")
                    .font(.subheadline)
                Spacer()
                Button {
                    controller.maxScaleKmh = customStore.toggled25ModeScale(currentMaxScaleKmh: controller.maxScaleKmh)
                } label: {
                    Text(is25Mode ? "25 码封顶" : "常规 (\(Int(controller.maxScaleKmh.rounded())) km/h)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            is25Mode ? Color.orange : Color(uiColor: .tertiarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .foregroundStyle(is25Mode ? .white : .primary)
                }
                .buttonStyle(.plain)
            }
            Divider()
            Toggle(isOn: $controller.nitroEnabled) {
                Label("氮气加速特效", systemImage: "flame.fill")
                    .font(.subheadline)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("爆闪延迟")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(strobeBadge)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            (controller.nitroEnabled ? Color.accentColor : Color.secondary).opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(controller.nitroEnabled ? Color.accentColor : .secondary)
                }
                HStack(spacing: 6) {
                    ForEach(strobePresets, id: \.value) { preset in
                        let isInfinitePreset = NitroBoostConfig.isInfiniteStrobeDelay(preset.value)
                        let isSelected = controller.nitroEnabled && (isInfinitePreset
                            ? NitroBoostConfig.isInfiniteStrobeDelay(displayDelay)
                            : (!NitroBoostConfig.isInfiniteStrobeDelay(displayDelay) && abs(displayDelay - preset.value) < 0.05))
                        Button {
                            if !controller.nitroEnabled {
                                controller.nitroEnabled = true
                            }
                            controller.nitroStrobeDelaySec = preset.value
                            controller.logNitroStrobeDelayChange()
                        } label: {
                            Text(preset.label)
                                .font(.caption2.weight(isSelected ? .semibold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    isSelected ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Divider()
            HStack(spacing: 10) {
                Button {
                    showBLESettings = true
                } label: {
                    Label("原车蓝牙", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    confirmResetTrip = true
                } label: {
                    Label("清零行程", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .customNativeCard()
    }
}

// MARK: - 2. 导航 Tab（内嵌高清高德 / Apple Maps 切换条 + 复用上游导航页）

struct CustomNavigationTabView: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore
    @State private var showOfflineMapSheet = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "map.fill")
                        .foregroundStyle(.blue)
                        .font(.caption.weight(.semibold))
                    Picker("底图源", selection: $customStore.mapTileProvider) {
                        Text("高清高德").tag(MapTileProviderMode.amapHD)
                        Text("Apple").tag(MapTileProviderMode.appleMaps)
                        Text("静态图").tag(MapTileProviderMode.amapStatic)
                        Text("本地离线").tag(MapTileProviderMode.localMBTiles)
                    }
                    .pickerStyle(.segmented)
                }

                HStack(spacing: 8) {
                    let net = customStore.mapNetworkConnectivityState
                    let cap = MapTileProviderOfflineCapability.capability(for: customStore.mapTileProvider)
                    Label(net.shortLabel, systemImage: net.isDashboardHotspot ? "wifi.exclamationmark" : (net.isOfflineOrDegraded ? "wifi.slash" : "wifi"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(net.isDashboardHotspot || net.isOfflineOrDegraded ? .orange : .secondary)
                        .lineLimit(1)

                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(cap.supportsPersistentOfflineCache ? (customStore.selectedMBTilesPackId != nil ? "离线包就绪" : "未导入离线包") : "仅在线临时缓存")
                        .font(.caption2)
                        .foregroundStyle(cap.supportsPersistentOfflineCache && customStore.selectedMBTilesPackId != nil ? .green : .secondary)
                        .lineLimit(1)

                    Spacer()

                    Button {
                        showOfflineMapSheet = true
                    } label: {
                        Label("离线与状态", systemImage: "tray.and.arrow.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .sheet(isPresented: $showOfflineMapSheet) {
                NavigationStack {
                    OfflineMapCacheView(customStore: customStore)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("完成") { showOfflineMapSheet = false }
                            }
                        }
                }
            }

            Divider()

            NavigationEnergyCardView(controller: controller, customStore: customStore)
            NavigationTargetSocCardView(controller: controller, customStore: customStore)

            Divider()

            NavigationSheetView(controller: controller)
        }
    }
}

// MARK: - 3. 设备连接管理视图（九号原车蓝牙 + 彦阳/智能 BMS 电池蓝牙）

struct CustomConnectTabView: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore
    var dismissModalsToken: Int = 0

    var body: some View {
        NavigationStack {
            CustomConnectContentView(
                controller: controller,
                customStore: customStore,
                dismissModalsToken: dismissModalsToken
            )
        }
    }
}

struct CustomConnectContentView: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore
    var dismissModalsToken: Int = 0
    @State private var showBLESettings = false
    @State private var showBLEPairing = false
    @State private var showBatterySettings = false

    var body: some View {
        Form {
                Section {
                    HStack {
                        Label("连接状态", systemImage: "antenna.radiowaves.left.and.right")
                        Spacer()
                        Text(controller.bleState.statusText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(controller.bleState.isConnected ? .green : .secondary)
                    }

                    Button {
                        showBLESettings = true
                    } label: {
                        HStack {
                            Label("原车蓝牙连接与离线密钥", systemImage: "key.horizontal.fill")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Button {
                        showBLEPairing = true
                    } label: {
                        HStack {
                            Label("一键按 P 键配对九号车辆", systemImage: "link.badge.plus")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Toggle("优先使用原车蓝牙车速", isOn: $controller.preferBLETelemetry)
                } header: {
                    Text("九号原车蓝牙")
                } footer: {
                    Text("手动导入 32/64 位 Hex 离线密钥将默认直连 V2 握手，并自动采用车辆实际广播名派生认证密钥。")
                }

                Section {
                    NavigationLink {
                        YYBMSHealthDetailView(controller: controller, customStore: customStore)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "battery.100percent.bolt")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(controller.bmsState.isConnected ? .green : .secondary)
                                .frame(width: 32)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("彦阳 YYBMS 电池健康")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(controller.bmsState.isConnected ? "在线" : "未连接")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            (controller.bmsState.isConnected ? Color.green : Color.secondary).opacity(0.14),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(controller.bmsState.isConnected ? .green : .secondary)
                                }
                                Text(yanyangHealthSummaryLine)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    HStack {
                        Label("当前电量来源", systemImage: "bolt.batteryblock.fill")
                        Spacer()
                        Text(controller.resolvedBattery.summaryText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Button {
                        showBatterySettings = true
                    } label: {
                        HStack {
                            Label("彦阳 YYBMS 保护板设置", systemImage: "slider.horizontal.3")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                } header: {
                    Text("电池与彦阳 BMS 蓝牙")
                } footer: {
                    Text("已默认锁定彦阳 (YYBMS) 蓝牙保护板协议（严格只读），点击上方卡片可查看逐串电芯电压柱状图、压差与保护状态。")
                }
            }
            .navigationTitle("设备连接")
            .sheet(isPresented: $showBLESettings) {
                BLESettingsView(controller: controller, initialPage: .settings)
            }
            .sheet(isPresented: $showBLEPairing) {
                BLESettingsView(controller: controller, initialPage: .pairing)
            }
            .sheet(isPresented: $showBatterySettings) {
                BatterySettingsView(controller: controller, lockedBMSKind: .yanyang)
            }
        .onChange(of: dismissModalsToken) { _ in
            showBLESettings = false
            showBLEPairing = false
            showBatterySettings = false
        }
    }

    private var yanyangHealthSummaryLine: String {
        let bms = controller.bmsTelemetry
        if !controller.bmsState.isConnected {
            return "查看逐串电芯电压、压差、本趟极值与保护状态"
        }
        var parts: [String] = []
        if let soc = bms.socPercent { parts.append("SOC \(soc)%") }
        if let v = bms.packVoltageVolts { parts.append(String(format: "%.1fV", v)) }
        if let d = bms.deltaCellMillivolts { parts.append("压差 \(d)mV") }
        if parts.isEmpty {
            return "已连接，点击查看逐串电芯与保护板明细"
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 4. 设置 Tab（聚焦投屏 / 速度矫正 / 地图清晰度 / 蓝牙）

struct CustomSettingsTabView: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore
    @Binding var colorSchemeRaw: String
    var dismissModalsToken: Int = 0
    @State private var showBLESettings = false
    @State private var showDiagnosticLogs = false
    @State private var copiedLogHint = false
    @State private var batterySavedHint = false
    @State private var exportedShareItem: CustomShareableURL?
    @State private var targetIPDraft: String = ""
    @State private var targetIPFeedback: String? = nil
    @State private var targetIPFeedbackIsError: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("设备连接") {
                    NavigationLink {
                        CustomConnectContentView(
                            controller: controller,
                            customStore: customStore,
                            dismissModalsToken: dismissModalsToken
                        )
                    } label: {
                        let bleText = controller.bleState.isConnected ? "原车蓝牙已连" : "原车蓝牙未连"
                        let bmsText: String = {
                            guard controller.bmsState.isConnected else { return "彦阳 BMS 未连" }
                            if let soc = controller.bmsTelemetry.socPercent {
                                return "彦阳 BMS \(soc)%"
                            }
                            return "彦阳 BMS 在线"
                        }()
                        let anyConnected = controller.bleState.isConnected || controller.bmsState.isConnected
                        HStack(spacing: 12) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(anyConnected ? .green : .blue)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("原车蓝牙与彦阳 BMS")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("\(bleText) · \(bmsText)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section("外观与仪表") {
                    Picker("界面外观", selection: $colorSchemeRaw) {
                        ForEach(CustomColorSchemePreference.allCases) { pref in
                            Text(pref.title).tag(pref.rawValue)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { customStore.dashboardLightModeEnabled },
                        set: { newValue in
                            customStore.dashboardLightModeEnabled = newValue
                            controller.triggerTFTNaviThemeSyncNow()
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("仪表日间白底模式")
                            Text("将所有深色仪表自动转为高对比白底黑字，保留彩色元素与上游 0 冲突同步")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $customStore.powerWaveformOverlayEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("实时功率波形与能耗浮窗")
                            Text("叠加近 15 秒功率波形、滑动 Wh/km 与动态续航；支持在全屏仪表中拖动调位（按主题分别记忆），0 改动主题源码")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if customStore.powerWaveformOverlayEnabled, !customStore.powerWaveformPositionsByTheme.isEmpty {
                        Button(role: .destructive) {
                            customStore.resetAllPowerWaveformPositions()
                        } label: {
                            HStack {
                                Text("重置全部主题浮窗位置")
                                Spacer()
                                Text("已自定义 \(customStore.powerWaveformPositionsByTheme.count) 个主题")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Toggle(isOn: $customStore.navigationEnergyOverlayEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("投屏显示导航到达电量")
                            Text("导航激活时在右上安全区紧凑显示到达预计电量与往返余量，平时 0 占位、0 改动主题源码")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $customStore.targetArrivalSocEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("导航页目标剩余电量反推")
                            Text("根据保底到达电量反推允许平均能耗 Wh/km 与经济巡航参考区间")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $customStore.targetArrivalSocCastOverlayEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("投屏显示目标电量预算提示")
                            Text("导航激活时在右上安全区叠加一行紧凑能耗预算胶囊，真实仪表回放自动隔离")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $customStore.safetyGuardianEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("电池 & 胎压主动安全告警条")
                            Text("平时 0 占位；仅在压差/高温/保护位/胎压异常时顶部弹出 5 秒防抖告警胶囊")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $customStore.autoStopOnPowerOffEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("熄火 / 断连自动停流并归档")
                            Text("九号原车 BLE 断连或熄火持续 5 秒后自动停止投屏并归档行程（不做上车自动拉起）")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("仪表型号", selection: $controller.dashboardModel) {
                        ForEach(NinebotDashboardModel.allCases, id: \.self) { model in
                            Text(model.displayName).tag(model)
                        }
                    }

                    Picker("表盘满量程", selection: $controller.maxScaleKmh) {
                        Text("25 km/h").tag(25.0)
                        Text("60 km/h").tag(60.0)
                        Text("80 km/h").tag(80.0)
                        Text("100 km/h").tag(100.0)
                        Text("120 km/h").tag(120.0)
                        Text("160 km/h").tag(160.0)
                    }
                    .onChange(of: controller.maxScaleKmh) { newValue in
                        customStore.rememberNon25MaxScaleKmh(newValue)
                    }

                    if controller.nitroEnabled {
                        let displayDelay = NitroBoostConfig.clampStrobeDelay(controller.nitroStrobeDelaySec)
                        let delayLabel: String = {
                            if NitroBoostConfig.isInfiniteStrobeDelay(displayDelay) { return "无限（仅爆闪）" }
                            if displayDelay <= 0.01 { return "0.0s（立即进入）" }
                            return String(format: "%.1f 秒", displayDelay)
                        }()
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("氮气爆闪延迟")
                                Spacer()
                                Text(delayLabel)
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.blue)
                            }
                            Slider(
                                value: $controller.nitroStrobeDelaySec,
                                in: NitroBoostConfig.minStrobeDelaySec...NitroBoostConfig.maxStrobeDelaySec,
                                step: 0.1
                            ) {
                                Text("氮气爆闪延迟")
                            } onEditingChanged: { editing in
                                if !editing {
                                    controller.logNitroStrobeDelayChange()
                                }
                            }
                        }
                    }
                }

                Section {
                    HStack {
                        Text("霍尔车速倍率")
                        Spacer()
                        Text(String(format: "%.3f×", customStore.hallSpeedMultiplier))
                            .font(.body.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                    Slider(
                        value: $customStore.hallSpeedMultiplier,
                        in: HallGPSSpeedCalibrator.minMultiplier...HallGPSSpeedCalibrator.maxMultiplier,
                        step: 0.005
                    )
                    Toggle("稳态巡航自动检测偏差", isOn: $customStore.hallAutoCalibrateEnabled)
                    Toggle("IMU 加速超前延迟补偿", isOn: $customStore.hallLeadCompensationEnabled)
                    if customStore.hallLeadCompensationEnabled {
                        HStack {
                            Text("超前补偿窗口")
                            Spacer()
                            Text(String(format: "%.2f s", customStore.hallLeadSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $customStore.hallLeadSeconds, in: 0.04...HallGPSSpeedCalibrator.maxLeadSeconds, step: 0.02)
                    }
                    Button("恢复默认 1.000×") {
                        customStore.resetCalibrationMultiplier()
                    }
                    .foregroundStyle(.orange)
                } header: {
                    Text("速度矫正（霍尔 vs GPS）")
                } footer: {
                    Text("显示车速 = 原始霍尔车速 × 倍率。开启自动检测后，稳态巡航时若霍尔与 GPS 存在持续偏差将弹窗提示一键校准。")
                }

                Section {
                    Toggle("跟随霍尔车速倍率", isOn: $customStore.odometerFollowHallMultiplier)
                    HStack {
                        Text("当前仪表里程倍率")
                        Spacer()
                        Text(String(format: "%.3f×", customStore.effectiveOdometerMultiplier))
                            .font(.body.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                    if !customStore.odometerFollowHallMultiplier {
                        Slider(
                            value: $customStore.odometerIndependentMultiplier,
                            in: OdometerCalibrationConstants.minMultiplier...OdometerCalibrationConstants.maxMultiplier,
                            step: 0.005
                        )
                        Button("恢复默认 1.000×") {
                            customStore.resetOdometerMultiplierToDefault()
                        }
                        .foregroundStyle(.orange)
                    }
                } header: {
                    Text("仪表里程倍率校准（原车仪表 vs GPS）")
                } footer: {
                    Text("校准仪表里程 = 原车仪表有效增量 × 倍率。作为独立校准与 GPS 交叉验证功能，不替换现有骑行统计、能耗与续航权威里程。")
                }

                Section {
                    Toggle("IMU 惯导加速融合（Smith Predictor）", isOn: $controller.imuFusionEnabled)
                    if controller.imuFusionEnabled {
                        Picker("GPS 内部延迟补偿", selection: Binding<Double>(
                            get: {
                                let presets: [Double] = [0.8, 1.4, 2.0]
                                let current = controller.gpsLagCompensationSec
                                return presets.min(by: { abs($0 - current) < abs($1 - current) }) ?? 1.4
                            },
                            set: { controller.gpsLagCompensationSec = $0 }
                        )) {
                            Text("0.8 秒（轻度）").tag(0.8)
                            Text("1.4 秒（标准）").tag(1.4)
                            Text("2.0 秒（激进）").tag(2.0)
                        }
                    }
                } header: {
                    Text("GPS + IMU 备用测速（未连蓝牙时生效）")
                } footer: {
                    Text("仅在未连接原车蓝牙或未启用蓝牙测速时，对上游 GPS+IMU 备用测速链路生效；与上方霍尔倍率校准及超前补偿相互独立。")
                }

                Section {
                    BatteryHistorySettings(store: customStore, target: resolvedBatteryProfileTarget)
                    Picker("电池化学体系", selection: $customStore.batteryConfigChemistry) {
                        ForEach(BatteryChemistry.allCases) { chem in
                            Text(chem.displayName).tag(chem)
                        }
                    }

                    Stepper(value: $customStore.batteryConfigCellCount, in: 0...36) {
                        HStack {
                            Text("电池串数")
                            Spacer()
                            Text(customStore.batteryConfigCellCount > 0 ? "\(customStore.batteryConfigCellCount)S" : "自动（读取 BMS）")
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("标称电压", selection: $customStore.batteryConfigNominalVoltage) {
                        Text("按串数与化学体系推导").tag(0.0)
                        Text("48 V").tag(48.0)
                        Text("54 V").tag(54.0)
                        Text("60 V").tag(60.0)
                        Text("72 V").tag(72.0)
                        Text("84 V").tag(84.0)
                        Text("96 V").tag(96.0)
                        Text("108 V").tag(108.0)
                    }

                    HStack {
                        Text("电池容量")
                        Spacer()
                        Text(String(format: "%.0f Ah", customStore.batteryConfigCapacityAh))
                            .font(.body.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                    Slider(value: $customStore.batteryConfigCapacityAh, in: 10.0...200.0, step: 1.0)

                    let target = resolvedBatteryProfileTarget
                    if let targetUUID = target.deviceUUID {
                        HStack {
                            Text(target.displayLabel)
                            Spacer()
                            Text(String(targetUUID.prefix(8)) + "…" + String(targetUUID.suffix(4)))
                                .font(.caption.monospaced())
                                .foregroundStyle(target.isOnline ? .green : .secondary)
                        }
                    } else {
                        HStack {
                            Text(target.displayLabel)
                            Spacer()
                            Text("全局默认")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !customStore.batteryConfigIsUserConfirmed {
                        Text("未配置当前设备电池规格，动态续航将显示 --，请在设置中确认电池规格")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if effectiveSelectedNominalVoltage == 54 {
                        Text("54 V 用于计算标称能量。仪表电压平台使用自动判断，不会修改充电器或 BMS。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if effectiveSelectedNominalVoltage >= 84.0 {
                        Text("84/96/108V 规格由定制动态续航与 BMS 独立生效；上游电压估算平台仅支持 48/60/72V，保存时将自动切回自动判断以避免档位冲突。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    Button {
                        let target = resolvedBatteryProfileTarget
                        let profile = customStore.saveUserConfirmedBatteryProfile(forTarget: target)
                        var updatedBat = controller.batterySettings
                        updatedBat.batteryChemistry = customStore.batteryConfigChemistry
                        updatedBat.batteryCapacityAh = customStore.batteryConfigCapacityAh
                        if let effV = profile.effectiveNominalVoltageV {
                            switch Int(effV.rounded()) {
                            case 48: updatedBat.voltagePlatform = .v48
                            case 60: updatedBat.voltagePlatform = .v60
                            case 72: updatedBat.voltagePlatform = .v72
                            default:
                                // Upstream BatteryVoltagePlatform only supports 48/60/72V; reset to auto
                                // so stale 48/60/72V locks never conflict with 84/96/108V custom packs.
                                updatedBat.voltagePlatform = .auto48Or72
                            }
                        }
                        controller.updateBatterySettings(updatedBat)
                        batterySavedHint = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            batterySavedHint = false
                        }
                    } label: {
                        HStack {
                            Image(systemName: batterySavedHint ? "checkmark.circle.fill" : "battery.100.bolt")
                                .foregroundStyle(batterySavedHint ? .green : .blue)
                            Text(batterySavedHint ? "已确认并保存到当前设备" : "确认并保存电池规格")
                        }
                    }
                } header: {
                    Text("电池规格与动态续航")
                } footer: {
                    Text("电池类型、串数、标称电压和容量按车辆分别保存。电芯电压波动不会改变你确认的设置。")
                }

                Section {
                    Picker("底图清晰度方案", selection: $customStore.mapTileProvider) {
                        ForEach(MapTileProviderMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    NavigationLink {
                        OfflineMapCacheView(customStore: customStore)
                    } label: {
                        HStack {
                            Label("离线底图包与网络状态", systemImage: "map.circle")
                            Spacer()
                            Text(customStore.mbtilesPacks.isEmpty ? "未导入" : "\(customStore.mbtilesPacks.count) 个包")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("导航底图")
                } footer: {
                    Text("高德与 Apple 在线底图受官方条款限制不支持持久化离线下载；需断网显示底图时请切换「本地离线包 (MBTiles)」并自行导入合法栅格包。")
                }

                Section("投屏与原车蓝牙") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("目标仪表 IP")
                            Spacer()
                            TextField(
                                controller.dashboardModel.defaultIP.isEmpty ? "留空自动发现" : controller.dashboardModel.defaultIP,
                                text: $targetIPDraft
                            )
                            .multilineTextAlignment(.trailing)
                            .font(.body.monospacedDigit())
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .disabled(controller.isStreamingToNinebot)
                            .foregroundStyle(controller.isStreamingToNinebot ? .secondary : .primary)
                        }
                        if controller.isStreamingToNinebot {
                            let activeIP = controller.activeStreamTargetIP ?? controller.targetIP
                            Text("投屏运行中已锁定（当前目标：\(activeIP.isEmpty ? "自动发现" : activeIP)），停止投屏后可修改")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        } else {
                            HStack(spacing: 10) {
                                Button("保存 IP") {
                                    let res = controller.applyTargetIPInput(targetIPDraft)
                                    targetIPFeedback = res.message
                                    targetIPFeedbackIsError = !res.ok
                                    if res.ok {
                                        targetIPDraft = controller.targetIP
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button("恢复默认") {
                                    let res = controller.restoreDefaultTargetIP()
                                    targetIPFeedback = res.message
                                    targetIPFeedbackIsError = !res.ok
                                    if res.ok {
                                        targetIPDraft = controller.targetIP
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        if let fb = targetIPFeedback {
                            Text(fb)
                                .font(.caption2)
                                .foregroundStyle(targetIPFeedbackIsError ? .red : .green)
                        }
                    }

                    Picker("目标帧率", selection: $controller.targetFps) {
                        ForEach(controller.dashboardModel.availableFpsOptions, id: \.self) { fps in
                            Text("\(fps) FPS").tag(fps)
                        }
                    }

                    Button {
                        showBLESettings = true
                    } label: {
                        HStack {
                            Label("原车蓝牙连接与凭证", systemImage: "antenna.radiowaves.left.and.right")
                            Spacer()
                            Text(controller.bleState.isConnected ? "已连接" : "未连接")
                                .font(.caption)
                                .foregroundStyle(controller.bleState.isConnected ? .green : .secondary)
                        }
                    }

                    Toggle("优先使用原车蓝牙车速", isOn: $controller.preferBLETelemetry)
                    Toggle("连上仪表 Wi-Fi 自动投屏", isOn: $controller.autoConnectAndCastOnDashboardWiFi)
                    Toggle("后台防挂起保活", isOn: $controller.keepAliveEnabled)
                    Toggle("省电模式", isOn: $controller.powerSavingEnabled)
                    Toggle("防官方 App 抢占", isOn: $controller.antiPreemptKeepalive)
                    Toggle("天气预警横幅", isOn: $controller.weatherAlertEnabled)
                }

                Section {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showDiagnosticLogs.toggle()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("诊断日志")
                                    .foregroundStyle(.primary)
                                Text("\(controller.logs.count) 条记录，\(controller.redactDiagnosticLogs ? "已默认脱敏，可直接导出提交" : "已关闭脱敏，请勿公开分享")")
                                    .font(.caption2)
                                    .foregroundStyle(controller.redactDiagnosticLogs ? Color.secondary : Color.orange)
                            }
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(showDiagnosticLogs ? 180 : 0))
                        }
                    }

                    if showDiagnosticLogs {
                        CustomDiagnosticsView(
                            controller: controller,
                            exportedShareItem: $exportedShareItem
                        )
                    }
                } header: {
                    Text("诊断与反馈")
                }

                Section("关于与开源声明") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("基于 zyfzsi/NinebotDash (GPL-3.0) 二次定制")
                            .font(.subheadline.weight(.medium))
                        Text("仪表核心与主题引擎遵循上游单一真源，保留原项目 LICENSE 与 NOTICE 署名。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("版本：\(customAboutVersionLabel)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .navigationTitle("设置")
            .onAppear {
                targetIPDraft = controller.targetIP
                customStore.syncBatteryProfileTarget(
                    onlineBMSDeviceUUID: controller.connectedBMSDeviceUUID,
                    onlineVehicleBLEDeviceUUID: controller.connectedVehicleBLEDeviceUUID,
                    preferredBMSDeviceUUID: controller.bmsConfig.preferredDeviceID
                )
            }
            .onChange(of: controller.targetIP) { newValue in
                if !controller.isStreamingToNinebot {
                    targetIPDraft = newValue
                }
            }
            .onChange(of: controller.dashboardModel) { _ in
                targetIPDraft = controller.targetIP
                targetIPFeedback = nil
                targetIPFeedbackIsError = false
            }
            .onChange(of: resolvedBatteryProfileTarget) { _ in
                customStore.syncBatteryProfileTarget(
                    onlineBMSDeviceUUID: controller.connectedBMSDeviceUUID,
                    onlineVehicleBLEDeviceUUID: controller.connectedVehicleBLEDeviceUUID,
                    preferredBMSDeviceUUID: controller.bmsConfig.preferredDeviceID
                )
            }
            .sheet(isPresented: $showBLESettings) {
                BLESettingsView(controller: controller, initialPage: .settings)
            }
            .sheet(item: $exportedShareItem) { item in
                CustomActivityShareSheet(items: [item.url])
            }
            .onChange(of: dismissModalsToken) { _ in
                showBLESettings = false
                exportedShareItem = nil
            }
        }
    }

    private var customAboutVersionLabel: String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        if let customTag = Bundle.main.object(forInfoDictionaryKey: "CustomReleaseTag") as? String,
           !customTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(customTag.trimmingCharacters(in: .whitespacesAndNewlines)) (Build \(build))"
        }
        return "v\(shortVersion) (Build \(build))"
    }

    private var resolvedBatteryProfileTarget: CustomBatteryProfileTarget {
        CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: controller.connectedBMSDeviceUUID,
            onlineVehicleBLEDeviceUUID: controller.connectedVehicleBLEDeviceUUID,
            preferredBMSDeviceUUID: controller.bmsConfig.preferredDeviceID
        )
    }

    private var effectiveSelectedNominalVoltage: Double {
        if customStore.batteryConfigNominalVoltage >= 24.0 {
            return customStore.batteryConfigNominalVoltage
        }
        if customStore.batteryConfigCellCount >= 6 {
            return CustomRideSessionHub.nominalVoltageForSpec(
                cellCount: customStore.batteryConfigCellCount,
                chemistry: customStore.batteryConfigChemistry
            ) ?? 0.0
        }
        return 0.0
    }
}

private struct BatteryHistorySettings: View {
    @ObservedObject var store: CustomFeatureStore
    let target: CustomBatteryProfileTarget
    @State private var pendingUUID: String?
    @State private var message: String?
    @State private var working = false

    private var bmsUUID: String? {
        switch target {
        case .onlineBMS(let id), .offlinePreferredBMS(let id): return id
        default: return nil
        }
    }

    var body: some View {
        let product = CustomBatteryPackProfile.Product.ditu54V90Ah
        let matches = store.batteryProduct == product && store.batteryConfigCapacityAh == 90
            && store.batteryConfigCellCount == 14 && store.batteryConfigNominalVoltage == 54
        Button(matches ? "取消狄兔型号标记" : "填入\(product.label)") {
            message = nil
            if matches {
                store.batteryProduct = nil
            } else {
                store.batteryProduct = product
                store.batteryConfigCellCount = 14
                store.batteryConfigNominalVoltage = 54
                store.batteryConfigCapacityAh = 90
            }
        }
        .buttonStyle(.borderless)
        if matches {
            Text(String(format: "标称 4860 Wh，实际可用能量待实测。设计满电 %.2f V/节（%.1f V），当前限充 %.2f V/节（%.1f V）。仅记录设置，不控制充电。",
                        product.designCellFullV, product.designCellFullV * 14,
                        product.chargeCellLimitV, product.chargeCellLimitV * 14))
                .font(.caption)
            if let id = bmsUUID,
               CustomRideSessionHub.shared.batteryProfile(forDeviceUUID: id)?.confirmedProduct == product {
                Button(working ? "正在归并…" : "将历史行程归入这块电池") {
                    pendingUUID = id
                }
                .buttonStyle(.borderless)
                .disabled(working || store.recordedTrips.isEmpty)
                .confirmationDialog("确认历史行程使用同一块电池？", isPresented: Binding(
                    get: { pendingUUID != nil }, set: { if !$0 { pendingUUID = nil } }
                ), presenting: pendingUUID) { uuid in
                    Button("确认归入 \(product.label)") { merge(uuid) }
                    Button("取消", role: .cancel) {}
                } message: { uuid in
                    Text("将未指定车辆和电池的历史行程，以及同一 BMS（\(uuid.prefix(8))）的旧 48V/54V 90Ah 档案归入此电池。跳过其他电池和自定义档案，不改动原始轨迹或实测数据。")
                }
            } else {
                Text("请连接电池 BMS，核对化学体系并在下方保存规格，再归并历史行程。")
                    .font(.caption)
            }
            if let message { Text(message).font(.caption) }
        }
    }

    private func merge(_ uuid: String) {
        guard bmsUUID == uuid, let profile = CustomRideSessionHub.shared.batteryProfile(forDeviceUUID: uuid),
              profile.confirmedProduct != nil else {
            message = "电池已切换，请重新确认。"
            return
        }
        working = true
        let trips = store.recordedTrips
        let metadata = RideV3ExtensionStore.shared
        let sidecar = metadata.sidecarStore
        Task { @MainActor in
            defer { working = false }
            do {
                let count = try await Task.detached(priority: .userInitiated) {
                    try sidecar.correctBatteryHistory(tripIDs: trips.map(\.id), deviceUUID: uuid, profile: profile)
                }.value
                metadata.reloadMetadataFromSidecarStore()
                message = count == 0 ? "没有需要归并的行程。" : "已归并 \(count) 趟行程。"
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

// MARK: - 4. 全屏横屏 HUD 预览

struct CustomFullScreenHUDView: View {
    @ObservedObject var controller: DashboardController
    @Environment(\.dismiss) private var dismiss

    private var aspectRatio: CGFloat {
        CGFloat(controller.dashboardModel.width) / CGFloat(max(1, controller.dashboardModel.height))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            CustomDashboardPreviewCanvas(store: controller.previewStore, aspectRatio: aspectRatio)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .customGlassCapsule()
            }
            .padding(16)
        }
        .statusBarHidden(true)
    }
}
#endif
