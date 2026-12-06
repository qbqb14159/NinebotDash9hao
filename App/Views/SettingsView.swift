import NavHUDCore
import SwiftUI

/// 原汁原味 iOS 系统设置风格（支持跟随系统 / 浅色 / 深色外观切换）
struct SettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var cachedWiFiIP: String?
    @State private var draftTargetIP: String = ""
    @State private var ipValidationError: String? = nil

    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "1.2.1"
        let build = info?["CFBundleVersion"] as? String ?? "20"
        return "v\(ver) (Build \(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. 外观模式 & 诊断中心入口
                Section("外观与诊断") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("外观模式")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("外观模式", selection: $coordinator.settings.appColorScheme) {
                            ForEach(AppColorSchemePreference.allCases) { scheme in
                                Text(scheme.title).tag(scheme)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    NavigationLink {
                        DiagnosticCenterView()
                            .environmentObject(coordinator)
                    } label: {
                        let alertCount = coordinator.diagnosticAlertCount
                        HStack(spacing: 12) {
                            Image(systemName: alertCount > 0 ? "exclamationmark.triangle.fill" : "stethoscope")
                                .foregroundStyle(alertCount > 0 ? .orange : .green)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("诊断日志与一键排障")
                                    .font(.subheadline.weight(.semibold))
                                Text("自动体检根因、YYBMS 原始 HEX 与报告导出（\(coordinator.diagnosticEntryCount) 条）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(alertCount > 0 ? "\(alertCount) 项异常" : "健康")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background((alertCount > 0 ? Color.orange : Color.green).opacity(0.15), in: Capsule())
                                .foregroundStyle(alertCount > 0 ? .orange : .green)
                        }
                    }

                    NavigationLink {
                        UserGuideView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "book.pages.fill")
                                .foregroundStyle(.blue)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("使用指南与常见问题")
                                    .font(.subheadline.weight(.semibold))
                                Text("车辆蓝牙联动、车速校准、高德 Key 避坑与 5012 冲突")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                // 2. 九号仪表无线投屏
                Section("九号仪表无线投屏") {
                    NavigationLink {
                        NinebotVehicleBLEView(ble: coordinator.vehicleBLEManager)
                            .environmentObject(coordinator)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .foregroundStyle(coordinator.vehicleBLEManager.connectionState.isAuthenticated ? .green : .blue)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("免九号出行开屏（车辆蓝牙）")
                                    .font(.subheadline.weight(.semibold))
                                Text("离线凭证 V2 认证 · 0x23:0x71 自动唤醒与原车车速")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(coordinator.vehicleBLEManager.credentials?.isConfigured == true ? (coordinator.vehicleBLEManager.connectionState.isAuthenticated ? "已认证" : "已配置") : "未配置")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background((coordinator.vehicleBLEManager.connectionState.isAuthenticated ? Color.green : Color.blue).opacity(0.14), in: Capsule())
                                .foregroundStyle(coordinator.vehicleBLEManager.connectionState.isAuthenticated ? .green : .blue)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("仪表尺寸协议")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(coordinator.settings.screenSize.protocolSubtitle)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.blue)
                        }
                        Picker("仪表尺寸协议", selection: $coordinator.settings.screenSize) {
                            ForEach(DashboardScreenSize.allCases) { size in
                                Text(size.segmentedTitle).tag(size)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("仪表 IP 地址")
                            Spacer()
                            TextField("192.168.1.1", text: $draftTargetIP)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .font(.body.monospacedDigit())
                                .frame(width: 136)
                                .onSubmit { applyDraftTargetIP() }
                            if draftTargetIP.trimmingCharacters(in: .whitespacesAndNewlines) != coordinator.settings.targetIP {
                                Button("应用") {
                                    applyDraftTargetIP()
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }
                        }
                        if let err = ipValidationError {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }

                    if let wifiIP = cachedWiFiIP {
                        HStack(spacing: 8) {
                            Text("当前 Wi-Fi (en0)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(wifiIP)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.blue)
                            if let gateway = NetworkInterfaceDiscovery.inferredGatewayIP(from: wifiIP) {
                                Button("用 \(gateway)") {
                                    draftTargetIP = gateway
                                    ipValidationError = nil
                                    coordinator.settings.targetIP = gateway
                                }
                                .font(.caption)
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }

                    Stepper(value: $coordinator.settings.targetFPS, in: 5...coordinator.settings.screenSize.maxFPS, step: 5) {
                        HStack {
                            Text("推流帧率")
                            Spacer()
                            Text("\(coordinator.settings.effectiveFPS) FPS" + (coordinator.settings.effectiveFPS == coordinator.settings.screenSize.recommendedFPS ? "（推荐）" : ""))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }

                    HStack(spacing: 6) {
                        ForEach(coordinator.settings.screenSize.fpsPresets, id: \.self) { fps in
                            let selected = coordinator.settings.effectiveFPS == fps
                            Button("\(fps)") {
                                coordinator.settings.targetFPS = fps
                            }
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .buttonStyle(.bordered)
                            .tint(selected ? .blue : .secondary)
                        }
                    }

                    Toggle("等红灯低帧排空（清车机缓冲防发糊）", isOn: $coordinator.settings.idleLowFPSDrainEnabled)
                    Toggle("锁屏静音后台保活（放兜里不中断）", isOn: $coordinator.settings.lockScreenKeepAlive)
                    Toggle(isOn: $coordinator.settings.weatherAlertEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("高德天气与下雨提醒横幅")
                            Text(
                                coordinator.weatherState.liveWeather.isEmpty
                                    ? "复用高德 Key · 15 分钟静默刷新 · 雨天 12 秒渐隐"
                                    : "当前实况：\(coordinator.weatherState.liveWeather)\(coordinator.weatherState.temperatureC.map { String(format: " %.0f°C", $0) } ?? "")"
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                // 3. 表盘刻度与速度融合（不重复显示仪表皮肤切换，皮肤在首页切换）
                Section("表盘刻度与速度融合") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("最高表底刻度")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("最高表底刻度", selection: $coordinator.settings.maxSpeedScale) {
                            ForEach(MaxSpeedScale.allCases) { scale in
                                Text(scale.title).tag(scale)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("加速度显示单位")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("加速度显示单位", selection: $coordinator.settings.accelerationUnit) {
                            ForEach(AccelerationUnit.allCases) { unit in
                                Text(unit.title).tag(unit)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("安全避让模式")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("安全避让模式", selection: $coordinator.settings.safeAreaMode) {
                            ForEach(HUDSafeAreaMode.allCases) { mode in
                                Text(mode.shortTitle).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("起步延迟补偿（Smith Predictor）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("起步延迟补偿", selection: $coordinator.settings.gpsLagPreset) {
                            ForEach(GPSLagPreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("颠簸路面抗抖动")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("颠簸路面抗抖动", selection: $coordinator.settings.bumpFilterLevel) {
                            ForEach(BumpFilterLevel.allCases) { level in
                                Text(level.title).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)
                }

                // 3.5 氮气加速特效（N₂O）
                Section("氮气加速特效（N₂O）") {
                    Toggle("开启氮气加速特效", isOn: $coordinator.settings.nitroConfig.enabled)
                        .tint(.purple)
                    if coordinator.settings.nitroConfig.enabled {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("触发方式")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("触发方式", selection: $coordinator.settings.nitroConfig.mode) {
                                ForEach(NitroTriggerMode.allCases) { mode in
                                    Text(mode.shortTitle).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            Text(coordinator.settings.nitroConfig.mode.title)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if coordinator.settings.nitroConfig.mode != .factoryOnly {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("算法触发灵敏度")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Picker("算法触发灵敏度", selection: $coordinator.settings.nitroConfig.sensitivity) {
                                    ForEach(NitroSensitivity.allCases) { sens in
                                        Text(sens.shortTitle).tag(sens)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                            Toggle("虚拟气罐冷却机制（满罐约 12.8 秒）", isOn: $coordinator.settings.nitroConfig.algorithmCooldownEnabled)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("特效配色（8 选 1）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                                ForEach(NitroColorPreset.allCases) { preset in
                                    let sel = coordinator.settings.nitroConfig.colorPreset == preset
                                    let rgb = preset.swatchRGB
                                    let col = Color(red: rgb.0, green: rgb.1, blue: rgb.2)
                                    Button {
                                        coordinator.settings.nitroConfig.colorPreset = preset
                                    } label: {
                                        HStack(spacing: 4) {
                                            Circle().fill(col).frame(width: 8, height: 8)
                                            Text(preset.title).font(.caption2.weight(.semibold))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(sel ? col.opacity(0.24) : Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(sel ? col : Color.clear, lineWidth: 1.5))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                // 4. 电池与续航估算参数
                Section("电池与续航估算参数") {
                    Stepper(value: $coordinator.settings.batteryNominalVoltage, in: 36...108, step: 1) {
                        LabeledContent("电池平台电压", value: "\(Int(coordinator.settings.batteryNominalVoltage)) V")
                    }

                    HStack(spacing: 8) {
                        ForEach([48, 54, 60, 72], id: \.self) { volts in
                            let selected = Int(coordinator.settings.batteryNominalVoltage.rounded()) == volts
                            Button("\(volts)V") {
                                coordinator.settings.batteryNominalVoltage = Double(volts)
                            }
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .buttonStyle(.bordered)
                            .tint(selected ? .blue : .secondary)
                        }
                    }

                    Stepper(value: $coordinator.settings.batteryCapacityAh, in: 10...200, step: 2) {
                        LabeledContent("额定电池容量", value: "\(Int(coordinator.settings.batteryCapacityAh)) Ah")
                    }

                    Stepper(value: $coordinator.settings.whPerKm, in: 15...60, step: 1) {
                        LabeledContent("平均能耗参考", value: "\(Int(coordinator.settings.whPerKm)) Wh/km")
                    }
                }

                // 5. 版本更新与关于（行程清零与模拟骑行已归属首页「仪表」，此处不再重复）
                Section {
                    Button {
                        coordinator.openWhatsNew()
                    } label: {
                        Label("查看 v1.6.0 新版特性", systemImage: "sparkles")
                    }

                    Button {
                        Task { await coordinator.checkForUpdates(manual: true) }
                    } label: {
                        HStack {
                            Label("检查新版本", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if coordinator.isCheckingUpdate {
                                ProgressView()
                            } else {
                                Text(coordinator.updateCheckStatusText)
                                    .font(.caption)
                                    .foregroundStyle(coordinator.availableUpdate != nil ? .blue : .secondary)
                            }
                        }
                    }
                    .disabled(coordinator.isCheckingUpdate)

                    if let update = coordinator.availableUpdate {
                        Link(destination: update.htmlURL) {
                            Label("前往下载 v\(update.latestVersion)（GitHub Releases）", systemImage: "arrow.down.circle.fill")
                        }
                    } else {
                        Link(destination: AppUpdateChecker.releasesPageURL) {
                            Label("打开 GitHub Releases 发布页", systemImage: "safari")
                        }
                    }
                } header: {
                    Text("版本更新与关于")
                } footer: {
                    Text("九号骑行仪表g · \(appVersionText) · 仅作个人自用学习研究")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 8)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                cachedWiFiIP = NetworkInterfaceDiscovery.wifiIPv4Address()
                draftTargetIP = coordinator.settings.targetIP
                ipValidationError = nil
            }
            .onChange(of: coordinator.settings.targetIP) { newIP in
                if draftTargetIP != newIP {
                    draftTargetIP = newIP
                    ipValidationError = nil
                }
            }
        }
    }

    private func applyDraftTargetIP() {
        let trimmed = draftTargetIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        let valid = parts.count == 4 && parts.allSatisfy { part in
            guard let num = Int(part), num >= 0 && num <= 255, !part.isEmpty else { return false }
            return String(num) == part || part == "0"
        }
        guard valid else {
            ipValidationError = "请输入有效 IPv4 地址（例如 192.168.1.1）"
            return
        }
        ipValidationError = nil
        draftTargetIP = trimmed
        coordinator.settings.targetIP = trimmed
    }
}
