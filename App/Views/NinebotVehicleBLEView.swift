import NavHUDCore
import SwiftUI

/// 九号车辆离线蓝牙凭证与免「九号出行」自动开屏（0x23:0x71）原生设置页
struct NinebotVehicleBLEView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @ObservedObject var ble: NinebotVehicleBLEManager

    @State private var snInput: String = ""
    @State private var keyInput: String = ""
    @State private var isEditingKey: Bool = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false

    var body: some View {
        Form {
            // 1. 实时状态
            Section("车辆蓝牙与开屏状态") {
                LabeledContent("蓝牙会话") {
                    Text(ble.connectionState.summaryText)
                        .foregroundStyle(ble.connectionState.isAuthenticated ? .green : .secondary)
                }
                LabeledContent("仪表开屏 (0x23:0x71)") {
                    Text(ble.projectionState.statusText)
                        .foregroundStyle(isProjectionActive ? .blue : .secondary)
                }
                if let speed = ble.freshVehicleSpeedKmh {
                    LabeledContent("原车霍尔实时车速") {
                        Text(String(format: "%.1f km/h", speed))
                            .font(.body.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                }
                if let creds = ble.credentials, creds.isConfigured {
                    LabeledContent("已绑定蓝牙名") {
                        Text(creds.effectiveBLEName)
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // 2. 免九号出行开屏与车速联动
            Section {
                Toggle("投屏时自动蓝牙开屏", isOn: $coordinator.settings.ninebotBLEAutoWakeEnabled)
                Picker("开屏指令模式", selection: $coordinator.settings.ninebotTFTProjectionMode) {
                    ForEach(NinebotTFTProjectionMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Toggle("优先显示原车蓝牙霍尔车速", isOn: $coordinator.settings.preferNinebotBLESpeed)
            } header: {
                Text("自动联动")
            } footer: {
                Text("开启后，点「开始投屏」会自动通过蓝牙白名单指令 0x23:0x71 唤醒 5 寸仪表切入投屏页，无需打开「九号出行」；原车霍尔车速 1:1 对齐车表，蓝牙断开时自动无缝回退 GPS+IMU。")
            }

            // 3. 离线凭证配置（仅本机 Keychain 加密存储）
            Section {
                HStack {
                    Text("车辆 SN / 蓝牙名")
                    Spacer()
                    TextField("如 3ZD... 或 NB...", text: $snInput)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .textContentType(.oneTimeCode)
                        .multilineTextAlignment(.trailing)
                        .font(.body.monospaced())
                        .frame(maxWidth: 190)
                }

                if let creds = ble.credentials, creds.isConfigured, !isEditingKey {
                    HStack {
                        Text("离线蓝牙密钥")
                        Spacer()
                        Text(creds.maskedBLEKey)
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                        Button("修改") {
                            keyInput = ""
                            isEditingKey = true
                        }
                        .font(.subheadline)
                    }
                } else {
                    TextField("粘贴 32 位（或 64 位）Hex 离线密钥", text: $keyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.oneTimeCode)
                        .font(.subheadline.monospaced())
                }

                Button("保存凭证并连接车辆") {
                    saveAndConnect()
                }
                .disabled(snInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (isEditingKey && keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))

                if let msg = feedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(feedbackIsError ? .red : .green)
                }

                if ble.credentials?.isConfigured == true {
                    HStack(spacing: 12) {
                        Button(ble.connectionState.isAuthenticated ? "断开蓝牙" : "连接车辆蓝牙") {
                            if ble.connectionState.isAuthenticated {
                                ble.disconnect()
                            } else {
                                ble.connectIfConfigured()
                            }
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        Button("清除凭证", role: .destructive) {
                            ble.clearCredentials()
                            snInput = ""
                            keyInput = ""
                            isEditingKey = true
                            feedbackMessage = "已清除本地凭证"
                            feedbackIsError = false
                        }
                    }
                }
            } header: {
                Text("离线蓝牙凭证（路线 A · 不顶号）")
            } footer: {
                Text("采用只读 V2 握手（0x5B → 0x5D），绝不发送 0x5C 写密钥或控车指令，不会影响官方「九号出行」的无感解锁与配对。凭证仅加密保存在本机钥匙串，绝不上传网络。")
            }

            // 4. 扫描附近九号车辆（辅助绑定蓝牙广播名）
            Section {
                Button {
                    if ble.isScanning {
                        ble.stopScan()
                    } else {
                        ble.startScanForBinding()
                    }
                } label: {
                    HStack {
                        Image(systemName: ble.isScanning ? "stop.circle" : "dot.radiowaves.left.and.right")
                        Text(ble.isScanning ? "停止扫描附近车辆" : "扫描附近九号车辆（自动获取蓝牙名）")
                    }
                }

                ForEach(ble.discoveredVehicles) { item in
                    Button {
                        snInput = item.name.uppercased()
                        ble.bindDiscoveredVehicle(item)
                        feedbackMessage = "已选中车辆蓝牙：\(item.name)"
                        feedbackIsError = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(item.hasNUSService ? "九号标准 NUS 通道" : "BLE 设备")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(item.rssi) dBm")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("车辆蓝牙扫描绑定")
            }

            // 5. 手动开屏 / 退屏调试
            if ble.credentials?.isConfigured == true {
                Section("实车开屏测试") {
                    Button {
                        ble.requestProjectionStart(mode: coordinator.settings.ninebotTFTProjectionMode, allowAfterDashboardExit: true)
                    } label: {
                        Label("立即发送 0x23:0x71 唤醒投屏", systemImage: "tv.and.mediabox")
                    }

                    Button(role: .destructive) {
                        ble.requestProjectionStop()
                    } label: {
                        Label("发送优雅退屏指令 (0x00)", systemImage: "xmark.rectangle")
                    }
                }
            }
        }
        .navigationTitle("免九号出行开屏")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let creds = ble.credentials {
                snInput = creds.sn
                isEditingKey = !creds.isConfigured
            } else {
                isEditingKey = true
            }
        }
    }

    private var isProjectionActive: Bool {
        if case .active = ble.projectionState { return true }
        return false
    }

    private func saveAndConnect() {
        let effectiveKey: String
        if isEditingKey || ble.credentials?.bleKeyHex.isEmpty != false {
            effectiveKey = keyInput
        } else {
            effectiveKey = ble.credentials?.bleKeyHex ?? ""
        }
        do {
            try ble.saveCredentials(sn: snInput, keyHex: effectiveKey)
            isEditingKey = false
            keyInput = ""
            feedbackMessage = "凭证已加密保存，正在连接车辆蓝牙…"
            feedbackIsError = false
            ble.connectIfConfigured()
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }
}
