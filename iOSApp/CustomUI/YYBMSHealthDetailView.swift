// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 功能 #5：彦阳 YYBMS 专属深度健康页（严格只读）
/// - 逐串电芯电压柱状图（红/蓝高亮最高串与最低串，顶部大字实时压差）
/// - 本趟极值卡片（最高压差、最高电芯/MOS 温度、峰值输出/回充功率、峰值充放电电流）
/// - 保护与均衡状态明细（保护板告警位、充放电 MOS、均衡状态、各路温感、设备信息）
struct YYBMSHealthDetailView: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore
    @State private var showBatterySettings = false

    private var bms: BMSTelemetry { controller.bmsTelemetry }
    private var isConnected: Bool { controller.bmsState.isConnected }
    private var extremes: CustomSessionBMSExtremes {
        CustomRideSessionHub.shared.currentSessionBMSExtremes()
    }

    private var validCellVoltages: [(index: Int, volts: Double)] {
        bms.cellVoltagesVolts.enumerated().compactMap { idx, v in
            (v.isFinite && v > 0.5 && v < 5.5) ? (idx + 1, v) : nil
        }
    }

    private var liveDeltaMv: Int? {
        if let d = bms.deltaCellMillivolts, d >= 0 {
            return d
        }
        if let lo = validCellVoltages.map(\.volts).min(),
           let hi = validCellVoltages.map(\.volts).max() {
            return max(0, Int(((hi - lo) * 1000.0).rounded()))
        }
        return nil
    }

    private var deltaTint: Color {
        guard let d = liveDeltaMv else { return .secondary }
        let warn = customStore.safetyCellDeltaThresholdMv
        if d >= warn { return .red }
        if d >= Int(Double(warn) * 0.7) { return .orange }
        return .green
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                heroDeltaAndOverviewCard
                cellVoltageBarChartCard
                sessionExtremesCard
                protectionAndBalancingCard
                temperatureAndDeviceCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("彦阳 YYBMS 健康")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showBatterySettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
            }
        }
        .sheet(isPresented: $showBatterySettings) {
            BatterySettingsView(controller: controller, lockedBMSKind: .yanyang)
        }
    }

    // MARK: - 1. 顶部实时压差 Hero + 核心电参总览

    private var heroDeltaAndOverviewCard: some View {
        VStack(spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isConnected ? Color.green : Color.secondary)
                        .frame(width: 8, height: 8)
                    Text(controller.bmsState.statusText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isConnected ? .primary : .secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text("只读监测")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("实时单体压差")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(liveDeltaMv.map { "\($0)" } ?? "--")
                            .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(deltaTint)
                        Text("mV")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("告警阈值 \(customStore.safetyCellDeltaThresholdMv) mV")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let soc = bms.socPercent {
                        Text("SOC \(soc)%")
                            .font(.title3.weight(.bold).monospacedDigit())
                            .foregroundStyle(soc <= 20 ? .orange : .green)
                    } else {
                        Text("SOC --")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if let cycles = bms.cycleCount {
                        Text("循环 \(cycles) 次")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 10
            ) {
                compactMetric(
                    title: "总电压",
                    value: bms.packVoltageVolts.map { String(format: "%.2f V", $0) } ?? "--"
                )
                compactMetric(
                    title: "实时电流",
                    value: bms.currentAmps.map { String(format: "%+.1f A", $0) } ?? "--",
                    valueColor: currentTint(bms.currentAmps)
                )
                compactMetric(
                    title: "实时功率",
                    value: bms.dischargePowerWatts.map { "\(Int($0.rounded())) W" } ?? "--",
                    valueColor: powerTint(bms.dischargePowerWatts)
                )
                compactMetric(
                    title: "剩余容量",
                    value: bms.remainingCapacityAh.map { String(format: "%.1f Ah", $0) } ?? "--"
                )
                compactMetric(
                    title: "标称容量",
                    value: bms.designCapacityAh.map { String(format: "%.1f Ah", $0) } ?? "--"
                )
                compactMetric(
                    title: "电芯串数",
                    value: resolvedCellCountText
                )
            }
        }
        .padding(16)
        .customNativeCard()
    }

    private var resolvedCellCountText: String {
        if !validCellVoltages.isEmpty {
            return "\(validCellVoltages.count) S"
        }
        if let count = bms.cellCount, count > 0 {
            return "\(count) S"
        }
        return "--"
    }

    // MARK: - 2. 逐串电芯电压柱状图

    private var cellVoltageBarChartCard: some View {
        let cells = validCellVoltages
        let minItem = cells.min(by: { $0.volts < $1.volts })
        let maxItem = cells.max(by: { $0.volts < $1.volts })
        let avgVolts: Double? = cells.isEmpty ? nil : cells.map(\.volts).reduce(0, +) / Double(cells.count)

        return VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: "逐串电芯电压",
                systemImage: "chart.bar.fill",
                trailingText: cells.isEmpty ? "等待采样" : "\(cells.count) 串 · 均值 \(String(format: "%.3fV", avgVolts ?? 0))",
                tint: .indigo
            )

            if cells.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "battery.100percent.bolt")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(isConnected ? "等待保护板回传逐串电芯电压…" : "连接彦阳 YYBMS 后将实时显示逐串电芯柱状图")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                // 最高 / 最低串图例条
                HStack(spacing: 12) {
                    if let maxItem {
                        HStack(spacing: 4) {
                            Circle().fill(Color.red).frame(width: 7, height: 7)
                            Text(String(format: "最高 #%d  %.3fV", maxItem.index, maxItem.volts))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.red)
                        }
                    }
                    if let minItem {
                        HStack(spacing: 4) {
                            Circle().fill(Color.blue).frame(width: 7, height: 7)
                            Text(String(format: "最低 #%d  %.3fV", minItem.index, minItem.volts))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.blue)
                        }
                    }
                    Spacer()
                }

                let loV = minItem?.volts ?? 3.0
                let hiV = maxItem?.volts ?? 4.2
                let span = max(0.05, hiV - loV)
                let chartFloor = max(0.0, loV - span * 0.35)
                let chartCeil = hiV + span * 0.25
                let chartRange = max(0.02, chartCeil - chartFloor)
                let chartHeight: CGFloat = 148

                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .bottomLeading) {
                        // 平均电压虚线参考线
                        if let avg = avgVolts {
                            let avgRatio = CGFloat(min(1.0, max(0.0, (avg - chartFloor) / chartRange)))
                            let yOffset = 22 + avgRatio * (chartHeight - 40)
                            VStack(spacing: 0) {
                                Spacer()
                                Rectangle()
                                    .fill(Color.clear)
                                    .frame(height: 1)
                                    .overlay(
                                        Rectangle()
                                            .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                            .foregroundStyle(Color.secondary.opacity(0.45))
                                    )
                                    .padding(.bottom, yOffset)
                            }
                        }

                        HStack(alignment: .bottom, spacing: 8) {
                            ForEach(cells, id: \.index) { cell in
                                let isMax = (cell.index == maxItem?.index) && (hiV - loV > 0.0005)
                                let isMin = (cell.index == minItem?.index) && (hiV - loV > 0.0005)
                                let ratio = CGFloat(min(1.0, max(0.08, (cell.volts - chartFloor) / chartRange)))
                                let barColor: Color = isMax ? .red : (isMin ? .blue : .teal)

                                VStack(spacing: 4) {
                                    Text(String(format: "%.3f", cell.volts))
                                        .font(.system(size: 9, weight: (isMax || isMin) ? .bold : .medium, design: .monospaced))
                                        .foregroundStyle(isMax ? .red : (isMin ? .blue : .secondary))
                                        .lineLimit(1)

                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(barColor.gradient)
                                        .frame(width: 24, height: max(12, ratio * (chartHeight - 40)))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .strokeBorder(
                                                    (isMax || isMin) ? barColor.opacity(0.9) : Color.clear,
                                                    lineWidth: 1
                                                )
                                        )

                                    Text("#\(cell.index)")
                                        .font(.system(size: 10, weight: (isMax || isMin) ? .bold : .regular, design: .monospaced))
                                        .foregroundStyle((isMax || isMin) ? barColor : .secondary)
                                }
                                .frame(width: 34)
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                    .frame(height: chartHeight + 16)
                }
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 3. 本趟极值卡片

    private var sessionExtremesCard: some View {
        let maxDelta = maxOptional(extremes.maxCellDeltaMv, liveDeltaMv)
        let liveMaxCellT = bms.temperaturesC.filter { $0.isFinite && $0 > -40 && $0 < 150 }.max()
        let maxCellT = maxOptional(extremes.maxCellTempC, liveMaxCellT)
        let maxMosT = maxOptional(extremes.maxMosTempC, bms.mosfetTempC)
        let peakOutW = max(extremes.peakPowerWatts, bms.peakPowerWatts)
        let peakRegenW = max(extremes.peakRegenWatts, bms.peakRegenWatts)
        let peakDisA = max(extremes.peakDischargeCurrentA, bms.currentAmps.map { $0 < 0 ? abs($0) : 0 } ?? 0)
        let peakChgA = max(extremes.peakChargeCurrentA, bms.currentAmps.map { $0 > 0 ? $0 : 0 } ?? 0)

        return VStack(alignment: .leading, spacing: 12) {
            CustomCardHeader(
                title: "本趟极值统计",
                systemImage: "waveform.path.ecg",
                tint: .orange
            )

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                extremeTile(
                    title: "最高压差",
                    value: maxDelta.map { "\($0) mV" } ?? "--",
                    tint: (maxDelta ?? 0) >= customStore.safetyCellDeltaThresholdMv ? .red : .primary
                )
                extremeTile(
                    title: "最高电芯温度",
                    value: maxCellT.map { String(format: "%.1f ℃", $0) } ?? "--",
                    tint: (maxCellT ?? 0) >= customStore.safetyCellTempThresholdC ? .red : .primary
                )
                extremeTile(
                    title: "最高 MOS 温度",
                    value: maxMosT.map { String(format: "%.1f ℃", $0) } ?? "--",
                    tint: (maxMosT ?? 0) >= customStore.safetyMosTempThresholdC ? .red : .primary
                )
                extremeTile(
                    title: "峰值输出 / 回充功率",
                    value: "\(Int(peakOutW.rounded())) W / \(Int(peakRegenW.rounded())) W",
                    tint: .primary
                )
                extremeTile(
                    title: "峰值放电电流",
                    value: peakDisA > 0.05 ? String(format: "%.1f A", peakDisA) : "--",
                    tint: .orange
                )
                extremeTile(
                    title: "峰值回充/充电电流",
                    value: peakChgA > 0.05 ? String(format: "%.1f A", peakChgA) : "--",
                    tint: .green
                )
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 4. 保护与均衡状态明细（只读）

    private var protectionAndBalancingCard: some View {
        let hasFault = bms.faultCode != 0 || !(bms.faultSummary ?? "").isEmpty
        let faultText: String = {
            if !hasFault { return "无保护告警" }
            let codeHex = String(format: "0x%llX", bms.faultCode)
            if let summary = bms.faultSummary, !summary.isEmpty {
                return "\(summary) (\(codeHex))"
            }
            return "保护位触发 (\(codeHex))"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "保护与均衡状态",
                systemImage: "shield.lefthalf.filled",
                trailingText: "严格只读",
                tint: hasFault ? .red : .green
            )

            statusRow(
                title: "保护板告警位",
                value: faultText,
                tint: hasFault ? .red : .green
            )
            Divider()
            statusRow(
                title: "充电 MOS 状态",
                value: mosText(bms.chargeMosfetOn),
                tint: mosTint(bms.chargeMosfetOn)
            )
            Divider()
            statusRow(
                title: "放电 MOS 状态",
                value: mosText(bms.dischargeMosfetOn),
                tint: mosTint(bms.dischargeMosfetOn)
            )
            Divider()
            statusRow(
                title: "电芯均衡状态",
                value: balancingText(bms.balancingActive),
                tint: bms.balancingActive == true ? .blue : .secondary
            )
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - 5. 温度传感器与设备信息

    private var temperatureAndDeviceCard: some View {
        let validTemps = bms.temperaturesC.enumerated().compactMap { idx, t in
            (t.isFinite && t > -40 && t < 150) ? (idx + 1, t) : nil
        }

        return VStack(alignment: .leading, spacing: 10) {
            CustomCardHeader(
                title: "温感探头与设备信息",
                systemImage: "thermometer.medium",
                tint: .teal
            )

            if validTemps.isEmpty && bms.mosfetTempC == nil {
                Text("暂无温度传感器读数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 84), spacing: 8)],
                    spacing: 8
                ) {
                    if let mosT = bms.mosfetTempC, mosT.isFinite {
                        tempChip(
                            label: "MOS",
                            tempC: mosT,
                            highThreshold: customStore.safetyMosTempThresholdC
                        )
                    }
                    ForEach(validTemps, id: \.0) { idx, t in
                        tempChip(
                            label: "电芯 T\(idx)",
                            tempC: t,
                            highThreshold: customStore.safetyCellTempThresholdC
                        )
                    }
                }
            }

            Divider()

            statusRow(
                title: "协议类型",
                value: bms.detectedProtocolLabel ?? "彦阳 YYBMS",
                tint: .primary
            )
            if let model = bms.deviceModel, !model.isEmpty {
                Divider()
                statusRow(title: "设备型号", value: model, tint: .secondary)
            }
            if let fw = bms.firmwareVersion, !fw.isEmpty {
                Divider()
                statusRow(title: "固件版本", value: fw, tint: .secondary)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Subcomponents & Helpers

    private func compactMetric(title: String, value: String, valueColor: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func extremeTile(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func statusRow(title: String, value: String, tint: Color) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .multilineTextAlignment(.trailing)
        }
    }

    private func tempChip(label: String, tempC: Double, highThreshold: Double) -> some View {
        let isHigh = tempC >= highThreshold
        return VStack(spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(String(format: "%.1f ℃", tempC))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(isHigh ? .red : .primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(
            isHigh ? Color.red.opacity(0.12) : Color(uiColor: .tertiarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private func mosText(_ state: Bool?) -> String {
        switch state {
        case .some(true): return "已开启"
        case .some(false): return "已关闭"
        case .none: return "未知"
        }
    }

    private func mosTint(_ state: Bool?) -> Color {
        switch state {
        case .some(true): return .green
        case .some(false): return .red
        case .none: return .secondary
        }
    }

    private func balancingText(_ state: Bool?) -> String {
        switch state {
        case .some(true): return "均衡中"
        case .some(false): return "未开启"
        case .none: return "未知"
        }
    }

    private func currentTint(_ amps: Double?) -> Color {
        guard let a = amps else { return .secondary }
        if a < -0.5 { return .orange }
        if a > 0.5 { return .green }
        return .primary
    }

    private func powerTint(_ watts: Double?) -> Color {
        guard let w = watts else { return .secondary }
        if w > 15 { return .orange }
        if w < -15 { return .green }
        return .primary
    }

    private func maxOptional<T: Comparable>(_ a: T?, _ b: T?) -> T? {
        switch (a, b) {
        case let (.some(x), .some(y)): return max(x, y)
        case let (.some(x), .none): return x
        case let (.none, .some(y)): return y
        case (.none, .none): return nil
        }
    }
}
#endif
