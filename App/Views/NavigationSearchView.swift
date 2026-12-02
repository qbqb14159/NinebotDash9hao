import NavHUDCore
import SwiftUI

/// 高德「Web服务」电动自行车骑行导航控制页（iOS 原生 InsetGrouped 风格，完美适配浅色/深色模式）
struct NavigationSearchView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var isEditingAmapKey = false

    var body: some View {
        NavigationStack {
            List {
                // 1. 当前导航状态区（独立 4Hz 节流观察，滚动零整页重绘）
                if coordinator.isNavigating, let dest = coordinator.activeRouteDestinationName {
                    ActiveNavStatusSection(
                        destinationName: dest,
                        metricsStore: coordinator.metricsStore,
                        onStop: { coordinator.stopNavigation() }
                    )
                }

                // 2. 骑行与显示偏好
                Section("骑行与显示偏好") {
                    Picker("路线模式", selection: $coordinator.settings.cyclingRouteMode) {
                        ForEach(CyclingRouteMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("HUD 导航样式", selection: $coordinator.settings.navDisplayMode) {
                        ForEach(NavDisplayMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("仪表左上角导航窗（全 19 套主题统一开关）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("仪表左上角导航窗", selection: $coordinator.settings.navWindowMode) {
                            ForEach(HUDNavWindowMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)
                }

                // 3. 目的地搜索与联想结果
                Section("目的地搜索（电动自行车路径规划）") {
                    HStack(spacing: 10) {
                        TextField("输入目的地名称或地址", text: $coordinator.searchQuery)
                            .textContentType(.location)
                            .submitLabel(.search)
                            .onSubmit {
                                coordinator.performPOISearch()
                            }

                        if coordinator.isSearchingPOI {
                            ProgressView()
                        } else {
                            Button("搜索") {
                                coordinator.performPOISearch()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }

                    if let banner = coordinator.navStatusBanner {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }

                    ForEach(coordinator.searchResults) { tip in
                        Button {
                            coordinator.startNavigation(to: tip)
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tip.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    let detail = [tip.district, tip.address].filter { !$0.isEmpty }.joined(separator: " · ")
                                    if !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }

                // 4. 最近目的地
                if !coordinator.recentDestinations.isEmpty {
                    Section("最近目的地") {
                        ForEach(coordinator.recentDestinations) { recent in
                            Button {
                                coordinator.startNavigation(to: recent)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(recent.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        if !recent.address.isEmpty {
                                            Text(recent.address)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Text("出发")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }

                // 5. 高德 Web 服务 Key 配置（无 SecureField，彻底杜绝 iPhone 保存密码弹窗）
                Section {
                    if isEditingAmapKey || coordinator.amapKeyInput.isEmpty {
                        TextField("粘贴高德「Web服务」Key", text: $coordinator.amapKeyInput)
                            .textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline.monospaced())

                        Button {
                            isEditingAmapKey = false
                            coordinator.saveAndVerifyAmapKey()
                        } label: {
                            HStack(spacing: 8) {
                                if coordinator.isVerifyingKey {
                                    ProgressView()
                                } else {
                                    Image(systemName: "checkmark.shield.fill")
                                }
                                Text("保存并校验高德 Key")
                            }
                        }
                        .disabled(coordinator.isVerifyingKey)
                    } else {
                        HStack {
                            Text(DiagnosticDoctor.maskKey(coordinator.amapKeyInput))
                                .font(.subheadline.monospaced())
                                .foregroundStyle(.primary)
                            Spacer()
                            Button("修改 Key") {
                                isEditingAmapKey = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    Text(coordinator.amapKeyStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("高德「Web服务」Key 配置")
                } footer: {
                    Text("请在高德开放平台申请「Web服务」Key（切勿选 iOS/JS 平台），IP 白名单留空。连九号无网热点时自动走蜂窝流量，弱网无缝切战术雷达。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("导航")
            .navigationBarTitleDisplayMode(.large)
        }
    }
}

private struct ActiveNavStatusSection: View {
    let destinationName: String
    @ObservedObject var metricsStore: LiveMetricsStore
    let onStop: () -> Void

    var body: some View {
        let m = metricsStore.metrics
        Section("正在导航") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "location.north.circle.fill")
                        .foregroundStyle(.blue)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(destinationName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text(m.navTurnSummary.isEmpty ? "正在规划前方路口…" : m.navTurnSummary)
                            .font(.subheadline)
                            .foregroundStyle(.blue)
                    }
                    Spacer()
                }

                HStack {
                    Text(m.navRemainingSummary)
                    Text("·")
                    Text(m.navETASummary)
                    Spacer()
                    Button("结束导航", role: .destructive, action: onStop)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }
}
