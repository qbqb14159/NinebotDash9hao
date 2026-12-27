// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// UI 2：目标剩余电量反推卡片（挂载于导航页能源卡片下方）
/// - 实时计算为保底目标 SOC 到达终点所允许的平均能耗 Wh/km、预算偏差与 5 态语义提示
/// - 经济时速样本可信时展示安全限速内的建议巡航速度区间
/// - 与投屏仪表简洁提示（`GlobalNavigationTargetSocOverlay`）共享独立开关与目标 SOC
struct NavigationTargetSocCardView: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore
    @State private var isExpanded: Bool = true

    private let quickPresets: [Int] = [15, 20, 30]

    private var isActiveNav: Bool {
        let st = controller.navHUDState.status
        return st == .navigating || st == .rerouting || st == .arrived
    }

    private var currentBatteryInput: LiveBatteryEnergyInput {
        CustomRideSessionHub.shared.currentBatteryEnergyInput(
            isDemoOrPreview: controller.isDemoMode
        )
    }

    private var currentLiveEnergy: LiveEnergyConsumptionInput {
        let overlay = CustomRideSessionHub.shared.currentOverlaySnapshot()
        return LiveEnergyConsumptionInput(metrics: overlay.energyMetrics)
    }

    private var evaluation: NavigationTargetSocEvaluation? {
        let bat = currentBatteryInput
        let live = currentLiveEnergy
        let base = customStore.cachedNavEnergyBaseline
        let targetSoc = Double(customStore.targetArrivalSocPercent)
        let ecoReport = customStore.cachedEcoSpeedReport

        if isActiveNav {
            let nav = controller.navHUDState
            let initialM = GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters
            let hasRerouted = GlobalNavigationEnergyOverlay.hasRerouted
            let totalM: Double? = {
                if let cached = GlobalNavigationEnergyOverlay.activeRouteTotalDistanceMeters, cached > 0 {
                    return cached
                }
                if !hasRerouted && nav.routeProgress > 0.05 && nav.routeProgress < 0.995 && nav.remainingDistanceMeters > 0 {
                    return nav.remainingDistanceMeters / (1.0 - nav.routeProgress)
                }
                return nil
            }()
            let target = NavigationRouteEnergyTarget(
                isNavigating: true,
                isArrived: nav.status == .arrived,
                isRerouting: nav.status == .rerouting,
                isDemoRoute: nav.isDemoRoute,
                remainingDistanceMeters: nav.remainingDistanceMeters,
                remainingDurationSeconds: nav.remainingDurationSeconds > 0 ? nav.remainingDurationSeconds : nil,
                routeTotalDistanceMeters: totalM,
                initialRouteTotalDistanceMeters: initialM,
                hasRerouted: hasRerouted,
                travelMode: nav.travelMode
            )
            let pred = NavigationEnergyPredictor.predict(
                battery: bat,
                liveEnergy: live,
                baseline: base,
                target: target
            )
            return NavigationTargetSocSolver.solve(
                battery: bat,
                liveEnergy: live,
                baseline: base,
                prediction: pred,
                targetArrivalSocPercent: targetSoc,
                remainingDistanceMeters: nav.remainingDistanceMeters,
                roadSpeedLimitKmh: nil,
                ecoSpeedReport: ecoReport
            )
        }

        // Candidate route preview state
        let routes = controller.navCandidateRoutes
        if !routes.isEmpty {
            let idx = min(max(0, controller.navSelectedCandidateIndex), routes.count - 1)
            let route = routes[idx]
            let target = NavigationRouteEnergyTarget(
                isNavigating: false,
                isDemoRoute: controller.isDemoMode,
                remainingDistanceMeters: route.totalDistanceMeters,
                remainingDurationSeconds: route.totalDurationSeconds,
                routeTotalDistanceMeters: route.totalDistanceMeters,
                trafficLightsCount: route.trafficLightsCount,
                travelMode: route.travelMode,
                usedLongDistanceFallback: route.usedLongDistanceFallback
            )
            let pred = NavigationEnergyPredictor.predict(
                battery: bat,
                liveEnergy: live,
                baseline: base,
                target: target
            )
            return NavigationTargetSocSolver.solve(
                battery: bat,
                liveEnergy: live,
                baseline: base,
                prediction: pred,
                targetArrivalSocPercent: targetSoc,
                remainingDistanceMeters: route.totalDistanceMeters,
                roadSpeedLimitKmh: nil,
                ecoSpeedReport: ecoReport
            )
        }

        return nil
    }

    var body: some View {
        if customStore.targetArrivalSocEnabled {
            Group {
                if let eval = evaluation {
                    activeBudgetCard(eval)
                } else {
                    idleTargetStrip
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
        }
    }

    // MARK: - Active / Candidate Route Budget Card

    private func activeBudgetCard(_ eval: NavigationTargetSocEvaluation) -> some View {
        let tone = statusColor(eval.status)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "target")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tone)
                        Text("目标到达电量反推")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text(eval.status.displayName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tone.opacity(0.14), in: Capsule())
                            .foregroundStyle(tone)
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    customStore.targetArrivalSocCastOverlayEnabled.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: customStore.targetArrivalSocCastOverlayEnabled ? "airplayvideo.circle.fill" : "airplayvideo")
                            .font(.caption2)
                        Text(customStore.targetArrivalSocCastOverlayEnabled ? "投屏已开" : "投屏关")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        customStore.targetArrivalSocCastOverlayEnabled ? Color.blue.opacity(0.15) : Color.secondary.opacity(0.12),
                        in: Capsule()
                    )
                    .foregroundStyle(customStore.targetArrivalSocCastOverlayEnabled ? .blue : .secondary)
                }
                .buttonStyle(.plain)
            }

            // Target SOC Quick Controls
            HStack(spacing: 6) {
                Text("目标保底 \(customStore.targetArrivalSocPercent)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)

                ForEach(quickPresets, id: \.self) { preset in
                    let selected = customStore.targetArrivalSocPercent == preset
                    Button {
                        customStore.targetArrivalSocPercent = preset
                    } label: {
                        Text("\(preset)%")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(selected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                            .foregroundStyle(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Stepper(
                    "",
                    value: $customStore.targetArrivalSocPercent,
                    in: 10...80,
                    step: 5
                )
                .labelsHidden()
                .scaleEffect(0.82, anchor: .trailing)
                .frame(width: 78, height: 24)
            }

            if isExpanded {
                if eval.status == .insufficientData {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(eval.notices.first ?? eval.unavailableReason?.userMessage ?? "当前数据不足，暂无法反推能耗预算")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        budgetCell(
                            title: "可用骑行能量",
                            value: eval.availableRideEnergyWh.map { "\(Int($0.rounded())) Wh" } ?? "--",
                            tint: (eval.availableRideEnergyWh ?? 0) > 0 ? .primary : .red
                        )
                        budgetCell(
                            title: "允许平均能耗",
                            value: eval.allowedWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--",
                            tint: tone
                        )
                        budgetCell(
                            title: "近期实际能耗",
                            value: eval.recentActualWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--",
                            tint: .primary
                        )
                        budgetCell(
                            title: "能耗预算偏差",
                            value: formatBudgetDelta(eval.budgetDeltaWhPerKm),
                            tint: (eval.budgetDeltaWhPerKm ?? 0) > 0 ? .red : .green
                        )
                        budgetCell(
                            title: "预计到达 SOC",
                            value: eval.predictedArrivalSocPercent.map { "\(Int($0.rounded()))%" } ?? "--",
                            tint: tone
                        )
                        budgetCell(
                            title: "剩余里程",
                            value: String(format: "%.1f km", eval.remainingDistanceKm),
                            tint: .secondary
                        )
                    }

                    // Eco Cruise Speed Suggestion
                    if let speedRange = eval.recommendedSpeedRangeKmh {
                        HStack(spacing: 6) {
                            Image(systemName: "gauge.with.dots.needle.33percent")
                                .font(.caption)
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(String(format: "建议经济巡航：%.0f–%.0f km/h（仅作经济性参考，请遵守限速）", speedRange.lowerBound, speedRange.upperBound))
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.teal)
                                if let note = eval.speedSuggestionNote {
                                    Text(note)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.teal.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if let note = eval.speedSuggestionNote {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if let firstNotice = eval.notices.first {
                        Text(firstNotice)
                            .font(.caption2)
                            .foregroundStyle(eval.status == .overBudget || eval.status == .unreachable ? tone : .secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Idle Strip (No active nav or candidate route)

    private var idleTargetStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "target")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.teal)
            Text("目标保底 SOC：\(customStore.targetArrivalSocPercent)%")
                .font(.caption2.weight(.semibold).monospacedDigit())
            Spacer()
            ForEach(quickPresets, id: \.self) { preset in
                let selected = customStore.targetArrivalSocPercent == preset
                Button {
                    customStore.targetArrivalSocPercent = preset
                } label: {
                    Text("\(preset)%")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(selected ? Color.teal : Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(selected ? .white : .primary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Helpers

    private func budgetCell(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(7)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func formatBudgetDelta(_ delta: Double?) -> String {
        guard let delta, delta.isFinite else { return "--" }
        if abs(delta) < 0.05 { return "0.0 Wh/km" }
        return String(format: "%@%.1f Wh/km", delta > 0 ? "+" : "", delta)
    }

    private func statusColor(_ status: NavigationTargetSocStatus) -> Color {
        switch status {
        case .normal: return .green
        case .nearBudget: return .orange
        case .overBudget, .unreachable: return .red
        case .insufficientData: return .secondary
        }
    }
}
#endif
