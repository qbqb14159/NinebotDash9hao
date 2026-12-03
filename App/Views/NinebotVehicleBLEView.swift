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
    @State private var showCredentialGuide: Bool = false
    @State private var showPButtonPairConfirm: Bool = false
    @State private var multiplierText: String = ""

    var body: some View {
        Form {
            // 1. 实时状态
            if ble.isWaitingForPButton {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "hand.tap.fill")
                            .font(.title2)
                            .foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("车机已进入配对状态！")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text("请现在短按车把上的 P 键确认配对，成功后将自动加密保存新凭证。")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.92))
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(Color.blue)
            }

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
                    let calibrated = HallGPSSpeedCalibrator.calibratedDisplaySpeed(
                        rawHallSpeedKmh: speed,
                        multiplier: coordinator.settings.hallSpeedMultiplier
                    )
                    LabeledContent("原车霍尔车速（原始 / 校准）") {
                        Text("\(String(format: "%.1f", speed)) / \(String(format: "%.1f", calibrated)) km/h")
                            .font(.body.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                }
                if let tp = ble.freshTirePressure {
                    LabeledContent("原厂胎压 / 胎温") {
                        let f = tp.frontPressureBar.map { String(format: "前 %.1fbar", $0) } ?? ""
                        let r = tp.rearPressureBar.map { String(format: "后 %.1fbar", $0) } ?? ""
                        Text([f, r].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(tp.hasPressureOrTempAlert ? .red : .green)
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
                Toggle("读取原厂胎压与胎温 (0x04:0x8A)", isOn: $coordinator.settings.ninebotTirePressureEnabled)
            } header: {
                Text("自动联动")
            } footer: {
                Text("开启后，点「开始投屏」会自动通过蓝牙白名单指令 0x23:0x71 唤醒 5 寸仪表切入投屏页；车速采用 15–18Hz 单在途闭环采样，蓝牙断开自动无缝回退 GPS+IMU；未安装原厂胎压传感器时界面自动零占位隐藏。")
            }

            // 2.5 霍尔车速倍率校准 & 加速超前补偿
            Section {
                Toggle("稳态巡航自动检测霍尔/GPS 偏差", isOn: $coordinator.settings.hallAutoCalibrateEnabled)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("霍尔速度倍率")
                        Spacer()
                        Text("\(String(format: "%.3f", coordinator.settings.hallSpeedMultiplier))×")
                            .font(.body.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                    Slider(
                        value: Binding(
                            get: { coordinator.settings.hallSpeedMultiplier },
                            set: {
                                coordinator.setHallSpeedMultiplier($0)
                                multiplierText = String(format: "%.3f", coordinator.settings.hallSpeedMultiplier)
                            }
                        ),
                        in: HallGPSSpeedCalibrator.minMultiplier...HallGPSSpeedCalibrator.maxMultiplier,
                        step: 0.005
                    )
                    HStack(spacing: 8) {
                        TextField("0.750 ~ 1.250", text: $multiplierText)
                            .keyboardType(.decimalPad)
                            .font(.subheadline.monospacedDigit())
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 112)
                        Button("应用") {
                            if let parsed = Double(multiplierText.replacingOccurrences(of: ",", with: ".")) {
                                coordinator.setHallSpeedMultiplier(parsed)
                                multiplierText = String(format: "%.3f", coordinator.settings.hallSpeedMultiplier)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Spacer()
                        Button("恢复 1.000×") {
                            coordinator.setHallSpeedMultiplier(1.000)
                            multiplierText = "1.000"
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(abs(coordinator.settings.hallSpeedMultiplier - 1.0) < 0.0005)
                    }
                }
                .padding(.vertical, 2)

                Toggle("加速超前延迟补偿（IMU 对齐原表）", isOn: $coordinator.settings.hallLeadCompensationEnabled)

                if coordinator.settings.hallLeadCompensationEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("超前补偿时间")
                            Spacer()
                            Text("\(Int((coordinator.settings.hallLeadSeconds * 1000).rounded())) ms")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $coordinator.settings.hallLeadSeconds, in: 0.04...0.30, step: 0.02)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("霍尔车速校准与低延迟")
            } footer: {
                Text("公式：显示速度 = 原始霍尔 × 倍率（推荐倍率 = GPS / 原始霍尔）。加速超前补偿利用 50Hz 惯导在明显加减速时抵消蓝牙与投屏编解码往返耗时，匀速巡航自动归零不过冲。")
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

                Button {
                    showCredentialGuide = true
                } label: {
                    Label("离线蓝牙凭证与隐私安全说明", systemImage: "info.circle")
                }

                if let msg = feedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(feedbackIsError ? .red : .green)
                }

                if let pairNotice = ble.pairingNotice {
                    Text(pairNotice)
                        .font(.caption)
                        .foregroundStyle(pairNotice.contains("❌") || pairNotice.contains("失败") || pairNotice.contains("超时") ? .red : .blue)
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

            // 4.5 可选本机按 P 键配对
            Section {
                Button {
                    keyInput = NinebotV2ReadOnlySession.generateRandom16ByteKeyHex()
                    isEditingKey = true
                    feedbackMessage = "已本地生成 32 位随机新密钥，点下方按钮可按车把 P 键写入"
                    feedbackIsError = false
                } label: {
                    Label("本地生成 16 字节随机新密钥", systemImage: "key.fill")
                }

                Button(role: .destructive) {
                    showPButtonPairConfirm = true
                } label: {
                    Label("下发新密钥并按 P 键配对 (0x5C)", systemImage: "hand.point.up.left.fill")
                }
                .disabled(snInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (isEditingKey && keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            } header: {
                Text("本机按 P 键配对（可选）")
            } footer: {
                Text("可先扫描选中本人车辆，生成本地随机密钥后按车把 P 键完成设备配对并加密保存。注意：0x5C 会覆盖车端原有蓝牙密码，可能影响其他客户端蓝牙直连，按需自行评估。")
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
        .preferredColorScheme(coordinator.settings.appColorScheme.swiftUIScheme)
        .onAppear {
            coordinator.applyWindowAppearance(coordinator.settings.appColorScheme)
            multiplierText = String(format: "%.3f", coordinator.settings.hallSpeedMultiplier)
            if let creds = ble.credentials {
                snInput = creds.sn
                isEditingKey = !creds.isConfigured
            } else {
                isEditingKey = true
            }
        }
        .onChange(of: coordinator.settings.hallSpeedMultiplier) { next in
            multiplierText = String(format: "%.3f", next)
        }
        .alert("确认下发新密钥（0x5C）？", isPresented: $showPButtonPairConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认配对", role: .destructive) {
                triggerExplicitPButtonPairing()
            }
        } message: {
            Text("该操作会通过 0x5C 将上方 32 位密钥写入车机（需短按车把 P 键确认），将覆盖车端原有蓝牙密码。请仅用于本人名下车辆测试。")
        }
        .sheet(isPresented: $showCredentialGuide) {
            NavigationStack {
                Form {
                    Section("功能边界与数据安全") {
                        Text("1. 本页面仅提供本地蓝牙 V2 通讯凭证录入与加密保存能力，面向已合法持有本人车辆离线凭证的个人开发者测试使用。\n2. 凭证仅加密存储于本机 iOS 钥匙串（Keychain），绝不上传任何服务器，导出诊断日志时也会自动掩码脱敏。\n3. 日常连接仅发送只读遥测与白名单投屏指令（0x23:0x71），绝不自动修改车辆参数或发送控车指令。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Section("使用须知") {
                        Text("• 车端仅保存单一蓝牙配对密码；若车端被其他客户端重新配对，本地旧凭证将失效，需同步更新。\n• 请勿将本工具用于任何非本人车辆或商业用途，一切使用风险由使用者自行承担。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("离线蓝牙凭证说明")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showCredentialGuide = false }
                    }
                }
            }
            .preferredColorScheme(coordinator.settings.appColorScheme.swiftUIScheme)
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
            feedbackMessage = "凭证已加密保存，正在连接并验证车辆蓝牙…"
            feedbackIsError = false
            ble.connectIfConfigured()
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    private func triggerExplicitPButtonPairing() {
        let effectiveKey: String
        if isEditingKey || ble.credentials?.bleKeyHex.isEmpty != false {
            effectiveKey = keyInput
        } else {
            effectiveKey = ble.credentials?.bleKeyHex ?? ""
        }
        do {
            try ble.startExplicitPButtonPairing(sn: snInput, newKeyHex: effectiveKey)
            feedbackMessage = nil
            feedbackIsError = false
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }
}
