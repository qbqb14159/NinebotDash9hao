import NavHUDCore
import SwiftUI

/// 原汁原味 iOS 系统设置风格（支持跟随系统 / 浅色 / 深色外观切换）
struct SettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "0.6.0"
        let build = info?["CFBundleVersion"] as? String ?? "11"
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

                    HStack {
                        Text("仪表 IP 地址")
                        Spacer()
                        TextField("192.168.1.1", text: $coordinator.settings.targetIP)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .font(.body.monospacedDigit())
                            .frame(width: 150)
                    }

                    if let wifiIP = NetworkInterfaceDiscovery.wifiIPv4Address() {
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
                            Text("\(coordinator.settings.effectiveFPS) FPS" + (coordinator.settings.effectiveFPS == 15 ? "（推荐）" : ""))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }

                    Toggle("等红灯低帧排空（清车机缓冲防发糊）", isOn: $coordinator.settings.idleLowFPSDrainEnabled)
                    Toggle("锁屏静音后台保活（放兜里不中断）", isOn: $coordinator.settings.lockScreenKeepAlive)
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
                        Text("导航显示模式")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("导航显示模式", selection: $coordinator.settings.navDisplayMode) {
                            ForEach(NavDisplayMode.allCases) { mode in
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

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("掠翼满载功率刻度")
                            Spacer()
                            Text("\(Int(coordinator.settings.maxPowerWatts)) W")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $coordinator.settings.maxPowerWatts, in: 1500...8000, step: 200)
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

                    VStack(alignment: .leading, spacing: 6) {
                        Text("彦阳电流方向（回收负功率校准）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("彦阳电流方向", selection: $coordinator.settings.bmsCurrentPolarity) {
                            ForEach(YYBMSCurrentPolarity.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        Text("若滑行回收显示正数，请切为「自动识别」或「反向取反」使动能回收显示负值翠绿光刃。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                // 5. 行程与调试
                Section {
                    Toggle("模拟骑行 & 彦阳模拟功率模式", isOn: $coordinator.settings.mockModeEnabled)
                    Button("清零单次行程与峰值功率", role: .destructive) {
                        coordinator.resetTrip()
                    }
                } header: {
                    Text("行程与无车调试")
                } footer: {
                    Text("九号骑行仪表g · \(appVersionText)")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 8)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
        }
    }
}
