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
    @State private var copiedLinkHint: Bool = false
    @State private var showPButtonPairConfirm: Bool = false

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
                    LabeledContent("原车霍尔实时车速") {
                        Text(String(format: "%.1f km/h", speed))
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
                Text("开启后，点「开始投屏」会自动通过蓝牙白名单指令 0x23:0x71 唤醒 5 寸仪表切入投屏页，无需打开「九号出行」；原车霍尔车速 1:1 对齐车表，蓝牙断开时自动无缝回退 GPS+IMU；未安装原厂胎压传感器时界面自动零占位隐藏。")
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
                    Label("如何获取离线蓝牙凭证？（免费开源指路）", systemImage: "questionmark.circle")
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

            // 4.5 内置现场取证与按 P 键配对（无需再装独立 NinebotKey）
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
                Text("内置取证与按 P 键配对（可选）")
            } footer: {
                Text("若你手头没有离线密钥，可先扫描选中车辆，点「本地生成随机新密钥」再点「按 P 键配对」完成现场取证并自动保存。注意：0x5C 会覆盖车端原密码，官方「九号出行」需重新配对才恢复。")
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
        .alert("确认下发新密钥（0x5C）？", isPresented: $showPButtonPairConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认配对", role: .destructive) {
                triggerExplicitPButtonPairing()
            }
        } message: {
            Text("该操作会通过 0x5C 将上方 32 位密钥写入车机（需短按车把 P 键确认），将覆盖车端原有蓝牙密码。配对后官方「九号出行」会暂时无法蓝牙直连，后续在官方 App 重新配对即可恢复。")
        }
        .sheet(isPresented: $showCredentialGuide) {
            NavigationStack {
                Form {
                    Section("方式一：提取官方原密码（推荐 · 不顶号）") {
                        Text("车端只存 1 份蓝牙密码。把官方「九号出行」当前正在用的 32 位原密码提取出来填进本 App，两个 App 共用同一密码，完全不影响官方无感解锁、感应上电与远程控车。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("提取方法（二选一）：\n1. 在 Root 安卓备机或电脑安卓模拟器（如 Mac 端 MuMu 模拟器 Pro、Android Studio 非 Play 镜像）安装官方「九号出行」并登录本人账号，只刷新同步出车辆（切勿解绑或重配）。\n2. 开启 Root 后进入 /data/data/ 下九号出行包名目录，查找 files/rust_lib/kv/ble_devices.json 或 databases/device-db 中的 32 位 Hex 密钥填入本 App。\n（注：新版九号出行云端接口响应已加密，iOS 普通代理抓包无法看到明文。）")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Section("方式二：本 App 内置按 P 键生成新密钥（0x5C）") {
                        Text("无需电脑或安卓机，直接在本页先扫描选中车辆 →「本地生成 16 字节随机新密钥」→「按 P 键配对 (0x5C)」并短按车把 P 键即可。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("⚠️ 顶号提醒：0x5C 会覆盖车端原有密码，官方「九号出行」会暂时无法蓝牙直连；随时回官方 App 重新配对即可恢复（但重配后本 App 新密钥会失效）。")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }

                    Section("开源协议参考") {
                        Text("https://github.com/liberty322/NinebotKey")
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.blue)
                            .textSelection(.enabled)

                        Link(destination: URL(string: "https://github.com/liberty322/NinebotKey")!) {
                            Label("在浏览器中打开 NinebotKey", systemImage: "safari")
                        }

                        Button {
                            UIPasteboard.general.string = "https://github.com/liberty322/NinebotKey"
                            copiedLinkHint = true
                        } label: {
                            Label(copiedLinkHint ? "已复制链接" : "复制项目地址", systemImage: copiedLinkHint ? "checkmark" : "doc.on.doc")
                        }
                    }

                    Section("安全与风险提示（必读）") {
                        Text("1. 请仅提取和使用本人名下车辆的离线蓝牙凭证，切勿将密钥或登录 Token 泄露给他人。\n2. 本 App 日常连接仅使用只读 V2 协议（0x5B → 0x5D）与闭合白名单开屏（0x23:0x71），绝不自动写参或控车；凭证仅加密保存在本机钥匙串，绝不上传网络。\n3. 凭证提取、0x5C 配对及第三方工具使用存在账号风控或绑定覆盖风险，相关风险由使用者自行承担。")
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
