// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

// MARK: - Trip Detail Card: Arrival SOC Prediction Review

struct TripArrivalReviewCardView: View {
    let reviews: [NavigationArrivalReviewRecord]
    @State private var isExpanded: Bool = true

    var body: some View {
        if reviews.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "target")
                            .foregroundStyle(.indigo)
                        Text("到达电量预测复盘")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(reviews.count) 次导航")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)

                if isExpanded {
                    ForEach(Array(reviews.enumerated()), id: \.element.id) { idx, rec in
                        if idx > 0 { Divider() }
                        reviewRow(rec, index: idx + 1)
                    }
                }
            }
            .padding(14)
            .customNativeCard()
        }
    }

    private func reviewRow(_ rec: NavigationArrivalReviewRecord, index: Int) -> some View {
        let initSnap = rec.initialSnapshot
        let out = rec.outcome

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(initSnap.destinationName.map { "导航 #\(index) · \($0)" } ?? "导航 #\(index)")
                    .font(.caption.weight(.semibold))
                Spacer()
                if out.isComparable {
                    Text(out.withinPredictedRange == true ? "命中区间" : "超出区间")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(out.withinPredictedRange == true ? Color.green : Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((out.withinPredictedRange == true ? Color.green : Color.orange).opacity(0.14), in: Capsule())
                } else {
                    Text("不计入统计")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                metricBox(
                    "出发预测到达",
                    String(format: "%.0f%%", initSnap.predictedArrivalSocPercent),
                    subtitle: String(format: "区间 %.0f–%.0f%%", initSnap.predictedArrivalSocLowPercent, initSnap.predictedArrivalSocHighPercent)
                )
                metricBox(
                    "实际到达电量",
                    out.actualArrivalSocPercent.map { String(format: "%.0f%%", $0) } ?? "--",
                    subtitle: String(format: "出发 %.0f%%", initSnap.departureSocPercent)
                )
                let errText: String = out.errorPercentagePoints.map { String(format: "%+.1f%%", $0) } ?? "--"
                let errColor: Color = {
                    guard let ae = out.absErrorPercentagePoints else { return .secondary }
                    if ae <= 3.0 { return .green }
                    if ae <= 6.0 { return .orange }
                    return .red
                }()
                metricBox(
                    "预测偏差",
                    errText,
                    subtitle: out.errorPercentagePoints.map { $0 >= 0 ? "实际多剩" : "实际少剩" } ?? "不可比较",
                    valueColor: errColor
                )
            }

            HStack(spacing: 12) {
                let predWh = String(format: "%.0f Wh", initSnap.estimatedConsumptionWh)
                let actWh = out.actualNetWh.map { String(format: "%.0f Wh", $0) } ?? "--"
                Text("预计/实际能耗：\(predWh) / \(actWh)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("置信度：\(confidenceLabel(initSnap.confidence))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if !out.invalidationReasons.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("影响因素：\(out.invalidationReasons.map(\.displayName).joined(separator: "、"))")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func metricBox(_ title: String, _ value: String, subtitle: String, valueColor: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(valueColor)
            Text(subtitle)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func confidenceLabel(_ c: NavigationEnergyConfidence) -> String {
        switch c {
        case .high: return "高"
        case .medium: return "中"
        case .low: return "低"
        }
    }
}

// MARK: - History Stats Card: Arrival SOC Prediction Accuracy

struct TripHistoryArrivalAccuracyCardView: View {
    let records: [NavigationArrivalReviewRecord]
    let activeTripIds: Set<String>

    enum WindowChoice: String, CaseIterable, Identifiable {
        case recent10 = "近10次"
        case recent30 = "近30次"
        case all = "全部"
        var id: String { rawValue }
    }

    @State private var selectedWindow: WindowChoice = .recent10
    @State private var selectedVehicle: String? = nil
    @State private var selectedBatteryKey: String? = nil

    private var summary: NavigationArrivalAccuracySummary {
        NavigationArrivalReviewAnalyzer.summarize(
            records: records,
            activeTripIds: activeTripIds,
            vehicleFilter: selectedVehicle,
            batteryKeyFilter: selectedBatteryKey
        )
    }

    private var activeStats: NavigationArrivalAccuracyWindowStats {
        switch selectedWindow {
        case .recent10: return summary.recent10
        case .recent30: return summary.recent30
        case .all: return summary.all
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("到达电量预测准确度", systemImage: "target")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Picker("窗口", selection: $selectedWindow) {
                    ForEach(WindowChoice.allCases) { w in
                        Text(w.rawValue).tag(w)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 190)
            }

            if !summary.availableVehicles.isEmpty || !summary.availableBatteries.isEmpty {
                HStack(spacing: 8) {
                    if !summary.availableVehicles.isEmpty {
                        Menu {
                            Button("全部车辆") { selectedVehicle = nil }
                            ForEach(summary.availableVehicles, id: \.self) { v in
                                Button(v) { selectedVehicle = v }
                            }
                        } label: {
                            Label(selectedVehicle ?? "全部车辆", systemImage: "scooter")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        }
                    }

                    if !summary.availableBatteries.isEmpty {
                        Menu {
                            Button("全部电池档案") { selectedBatteryKey = nil }
                            ForEach(summary.availableBatteries, id: \.key) { item in
                                Button(item.label) { selectedBatteryKey = item.key }
                            }
                        } label: {
                            let label = summary.availableBatteries.first(where: { $0.key == selectedBatteryKey })?.label ?? "全部电池档案"
                            Label(label, systemImage: "battery.100")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        }
                    }
                    Spacer()
                }
            }

            if activeStats.validSampleCount == 0 {
                Text("暂无有效到达预测复盘样本（偏航、取消、中途充电、换电池或 SOC 过期样本已自动排除）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    statCell("有效样本", "\(activeStats.validSampleCount) 次")
                    statCell("平均绝对误差 (MAE)", activeStats.maePercentagePoints.map { String(format: "%.1f 百分点", $0) } ?? "--")
                    statCell("平均有符号偏差", activeStats.meanSignedBiasPercentagePoints.map { String(format: "%+.1f 百分点", $0) } ?? "--")
                    statCell("预计区间命中率", activeStats.rangeHitRate.map { String(format: "%.0f%%", $0 * 100.0) } ?? "--")
                }
            }

            if summary.totalExcludedCount > 0 {
                Text("已排除 \(summary.totalExcludedCount) 条不可比较样本（仅记录展示，不自动修改预测算法与能耗基线）。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private func statCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
#endif
