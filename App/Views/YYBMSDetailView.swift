import NavHUDCore
import SwiftUI

/// 彦阳保护板（YYBMS）只读蓝牙管理与电芯详情页（iOS 原生 InsetGrouped 风格）
struct YYBMSDetailView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    var body: some View {
        YYBMSDetailContentView(
            coordinator: coordinator,
            bmsManager: coordinator.bmsManager,
            metricsStore: coordinator.metricsStore
        )
    }
}

private struct YYBMSDetailContentView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var bmsManager: YYBMSBluetoothManager
    @ObservedObject var metricsStore: LiveMetricsStore
    @State private var showUnbindConfirm = false

    var body: some View {
        let reading = metricsStore.metrics.activeBMSReading
        NavigationStack {
            List {
                // 1. 连接状态与极性配置
                Section("连接状态（严格只读 Modbus FC03）") {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(
                                coordinator.settings.mockModeEnabled
                                    ? "模拟彦阳保护板（调试中）"
                                    : (bmsManager.boundDeviceID != nil ? bmsManager.boundDeviceName : "未绑定彦阳保护板")
                            )
                            .font(.headline)
                            .foregroundStyle(
                                coordinator.settings.mockModeEnabled || bmsManager.boundDeviceID != nil ? .primary : .secondary
                            )
                            Text(coordinator.settings.mockModeEnabled ? "当前由模拟骑行器生成实时功率与 20 串电芯数据" : bmsManager.statusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(coordinator.settings.mockModeEnabled ? "模拟中" : bmsManager.phase.rawValue)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(phaseColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(phaseColor)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("电流方向（动能回收负功率）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("电流方向", selection: $coordinator.settings.bmsCurrentPolarity) {
                            ForEach(YYBMSCurrentPolarity.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)

                    if !coordinator.settings.mockModeEnabled {
                        Button {
                            if bmsManager.isScanning {
                                bmsManager.stopScan()
                            } else {
                                bmsManager.startScan()
                            }
                        } label: {
                            HStack {
                                Label(
                                    bmsManager.isScanning ? "停止扫描保护板" : "扫描附近彦阳保护板",
                                    systemImage: bmsManager.isScanning ? "stop.circle.fill" : "dot.radiowaves.left.and.right"
                                )
                                .font(.subheadline.weight(.semibold))
                                Spacer()
                                if bmsManager.isScanning {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }

                        if bmsManager.boundDeviceID != nil {
                            Button {
                                bmsManager.retryConnect()
                            } label: {
                                Label("立即重连当前保护板", systemImage: "arrow.clockwise")
                            }

                            Button(role: .destructive) {
                                showUnbindConfirm = true
                            } label: {
                                Label("解绑当前保护板", systemImage: "link.badge.minus")
                            }
                        }
                    }
                }

                // 2. 保护告警与实时参数
                if let reading {
                    if reading.hasAlarm {
                        Section {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.octagon.fill")
                                    .foregroundStyle(.red)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("保护板触发告警")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.red)
                                    Text(reading.alarmSummary ?? "存在保护或告警位")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    Section("实时电门功率与电池参数") {
                        LabeledContent("实时功率") {
                            if let p = reading.power {
                                Text(p < -20 ? "\(p) W（动能回收）" : "\(p) W")
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(p < -20 ? .green : .blue)
                            } else {
                                Text("-- W").foregroundStyle(.secondary)
                            }
                        }
                        LabeledContent("本次峰值功率") {
                            Text("\(metricsStore.metrics.peakPowerWatts) W（回收 \(metricsStore.metrics.peakRegenWatts) W）")
                                .monospacedDigit()
                        }
                        LabeledContent("电池总压") {
                            Text(String(format: "%.2f V", reading.voltage))
                                .monospacedDigit()
                        }
                        LabeledContent("实时电流") {
                            Text(reading.current.map { String(format: "%+.2f A", $0) } ?? "-- A")
                                .monospacedDigit()
                        }
                        LabeledContent("电量 SOC / SOH") {
                            let soc = reading.soc.map { "\($0)%" } ?? "--%"
                            let soh = reading.soh.map { " / SOH \($0)%" } ?? ""
                            Text(soc + soh).monospacedDigit()
                        }
                        LabeledContent("MOS 管温度") {
                            Text(reading.mosTemperature.map { String(format: "%.1f °C", $0) } ?? "-- °C")
                                .monospacedDigit()
                        }
                        LabeledContent("电芯最高温度") {
                            Text(reading.maxBatteryTemperature.map { String(format: "%.1f °C", $0) } ?? "-- °C")
                                .monospacedDigit()
                        }
                        LabeledContent("单体压差") {
                            Text(reading.cellDelta.map { String(format: "%.0f mV", $0 * 1000) } ?? "-- mV")
                                .monospacedDigit()
                        }
                    }

                    let validCells = reading.cells.enumerated().compactMap { idx, val -> (Int, Double)? in
                        guard let val else { return nil }
                        return (idx + 1, val)
                    }
                    if !validCells.isEmpty {
                        Section("单体电芯电压（共 \(validCells.count) 串）") {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))], spacing: 8) {
                                ForEach(validCells, id: \.0) { index, volts in
                                    let col = cellColor(volts, in: reading)
                                    VStack(spacing: 2) {
                                        Text("#\(index)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Text(String(format: "%.3fV", volts))
                                            .font(.caption.monospacedDigit().weight(.semibold))
                                            .foregroundStyle(col)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    if !reading.details.isEmpty {
                        Section("保护板协议信息") {
                            ForEach(reading.details.keys.sorted(), id: \.self) { key in
                                LabeledContent(key, value: reading.details[key] ?? "")
                            }
                        }
                    }
                }

                // 3. 附近蓝牙设备
                if !coordinator.settings.mockModeEnabled {
                    Section {
                        if bmsManager.discoveredDevices.isEmpty {
                            Text("点击上方「扫描保护板」搜索附近支持 FFE0 / FEE9 的彦阳蓝牙模块。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(bmsManager.discoveredDevices) { device in
                                Button {
                                    bmsManager.bindAndConnect(deviceID: device.id)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(device.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                if device.isLikelyYanyang {
                                                    Text("疑似彦阳")
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Color.blue.opacity(0.14), in: Capsule())
                                                        .foregroundStyle(.blue)
                                                }
                                            }
                                            Text("信号 \(device.rssi) dBm · \(device.id.uuidString.prefix(8))…")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if bmsManager.boundDeviceID == device.id {
                                            HStack(spacing: 4) {
                                                Image(systemName: "checkmark.circle.fill")
                                                Text("已绑定")
                                                    .font(.caption.weight(.semibold))
                                            }
                                            .foregroundStyle(.green)
                                        } else {
                                            Text("绑定连接")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("附近蓝牙设备")
                    } footer: {
                        Text("本模块严格遵守只读白名单（仅发送 Modbus FC03 读寄存器帧），绝不写入任何参数或修改均衡/MOS 开关状态。")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("电池")
            .navigationBarTitleDisplayMode(.large)
            .confirmationDialog(
                "确认解绑「\(bmsManager.boundDeviceName)」？",
                isPresented: $showUnbindConfirm,
                titleVisibility: .visible
            ) {
                Button("解绑保护板", role: .destructive) {
                    bmsManager.unbindDevice()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("解绑后会立即断开当前连接并停止自动回连，可随时重新扫描绑定。")
            }
        }
    }

    private var phaseColor: Color {
        if coordinator.settings.mockModeEnabled { return .green }
        switch coordinator.bmsManager.phase {
        case .receiving: return .green
        case .scanning, .connecting, .discovering, .subscribing, .waitingForData: return .blue
        case .stale, .reconnecting: return .orange
        case .bluetoothUnavailable, .protocolError: return .red
        case .idle: return .secondary
        }
    }

    private func cellColor(_ voltage: Double, in reading: YYBMSReading) -> Color {
        if let maxV = reading.maxCellVoltage, abs(voltage - maxV) < 0.0005 { return .blue }
        if let minV = reading.minCellVoltage, abs(voltage - minV) < 0.0005 { return .orange }
        return .primary
    }
}
