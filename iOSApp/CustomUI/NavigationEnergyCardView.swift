// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 导航到达剩余电量预测卡片（零侵入挂载在 `CustomNavigationTabView` 顶部）：
/// - 导航进行中：展示到达预计剩余电量 + 区间、预计耗电量、往返剩余电量、置信度与修正提示
/// - 候选路线规划态（最多 3 条）：并排对比各方案到达电量与耗电（不改动上游 `NavigationSheetView`）
/// - 空闲态：收起为 1 行轻量电量与历史能耗基线胶囊
struct NavigationEnergyCardView: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore

    private var isActiveNav: Bool {
        let st = controller.navHUDState.status
        return st == .navigating || st == .rerouting || st == .arrived
    }

    private var currentBatteryInput: LiveBatteryEnergyInput {
        // NAV-02 / NAV-03 / NAV-05: Execute the EXACT same read-only Hub channel as `CustomOverlayHub`,
        // strictly using raw unsynthesized BMS (5s) and raw Ninebot BLE (45s) freshness-gated inputs.
        return CustomRideSessionHub.shared.currentBatteryEnergyInput(
            isDemoOrPreview: controller.isDemoMode
        )
    }

    private var currentLiveEnergy: LiveEnergyConsumptionInput {
        let overlay = CustomRideSessionHub.shared.currentOverlaySnapshot()
        return LiveEnergyConsumptionInput(metrics: overlay.energyMetrics)
    }

    private var activePrediction: NavigationEnergyPrediction? {
        guard isActiveNav else { return nil }
        let nav = controller.navHUDState
        let initialM = GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters
        // NAV-10: Only treat as rerouted once a reroute has actually succeeded (`GlobalNavigationEnergyOverlay.hasRerouted`).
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
        return NavigationEnergyPredictor.predict(
            battery: currentBatteryInput,
            liveEnergy: currentLiveEnergy,
            baseline: customStore.cachedNavEnergyBaseline,
            target: target
        )
    }

    private var candidatePredictions: [(label: String, route: NavigationRoute, prediction: NavigationEnergyPrediction)] {
        let routes = controller.navCandidateRoutes
        guard !routes.isEmpty else { return [] }
        let labels = NavigationRoute.assignCandidateLabels(for: routes)
        let bat = currentBatteryInput
        let live = currentLiveEnergy
        let base = customStore.cachedNavEnergyBaseline
        return zip(routes.indices, routes).map { idx, route in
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
            let lbl = idx < labels.count ? labels[idx] : "方案 \(idx + 1)"
            return (lbl, route, pred)
        }
    }

    var body: some View {
        Group {
            if let pred = activePrediction {
                activeNavigationPredictionCard(pred)
            } else if !candidatePredictions.isEmpty {
                candidateRoutesComparisonCard(candidatePredictions)
            } else {
                idleBaselineStrip
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    // MARK: - 1. Active Navigation Prediction Card

    private func activeNavigationPredictionCard(_ p: NavigationEnergyPrediction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.batteryblock.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor(p))
                Text("到达电量预测")
                    .font(.caption.weight(.bold))
                Spacer()
                if let conf = p.confidence {
                    Text("\(p.batterySource?.displayLabel ?? "") · \(conf.displayLabel)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(statusColor(p).opacity(0.14), in: Capsule())
                        .foregroundStyle(statusColor(p))
                } else {
                    Text("数据不足")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }

            if p.isAvailable {
                HStack(spacing: 8) {
                    metricCell(
                        title: p.isArrived ? "当前剩余" : "到达预计",
                        primary: arrivalPrimaryText(p),
                        secondary: arrivalSecondaryText(p),
                        tint: statusColor(p)
                    )
                    metricCell(
                        title: "预计耗电",
                        primary: p.estimatedConsumptionWh.map { "\(Int($0.rounded())) Wh" } ?? "--",
                        secondary: p.effectiveWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "--",
                        tint: .primary
                    )
                    metricCell(
                        title: "往返预计",
                        primary: roundTripPrimaryText(p),
                        secondary: roundTripSecondaryText(p),
                        tint: roundTripTint(p)
                    )
                }

                if let firstNotice = p.notices.first {
                    let weightPct = Int((p.liveBlendWeight * 100).rounded())
                    Text(
                        weightPct > 0
                            ? "剩余 \(String(format: "%.1f", p.remainingDistanceKm)) km · 实时能耗权重 \(weightPct)% · \(firstNotice)"
                            : "剩余 \(String(format: "%.1f", p.remainingDistanceKm)) km · \(firstNotice)"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(p.unavailableReason?.userMessage ?? "暂无法计算到达电量")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 2. Candidate Routes Comparison Card

    private func candidateRoutesComparisonCard(_ items: [(label: String, route: NavigationRoute, prediction: NavigationEnergyPrediction)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.batteryblock.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
                Text("候选路线电量预估")
                    .font(.caption.weight(.bold))
                Spacer()
                if let firstAvail = items.first(where: { $0.prediction.isAvailable }),
                   let wh = firstAvail.prediction.effectiveWhPerKm {
                    Text(String(format: "基准 %.0f Wh/km", wh))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let first = items.first, !first.prediction.isAvailable {
                Text(first.prediction.unavailableReason?.userMessage ?? "数据不足，暂无法预估候选路线电量")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(items.prefix(3).enumerated()), id: \.offset) { idx, item in
                        let selected = idx == controller.navSelectedCandidateIndex
                        let p = item.prediction
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .foregroundStyle(selected ? .blue : .secondary)
                            Text(arrivalPrimaryText(p))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(statusColor(p))
                            Text(
                                p.estimatedConsumptionWh.map { "耗 \(Int($0.rounded()))Wh" } ?? "--"
                            )
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(7)
                        .background(
                            selected ? Color.blue.opacity(0.10) : Color(uiColor: .tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? Color.blue.opacity(0.5) : Color.clear, lineWidth: 1)
                        )
                    }
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 3. Idle Baseline Strip

    private var idleBaselineStrip: some View {
        let base = customStore.cachedNavEnergyBaseline
        let bat = currentBatteryInput
        let bmsFresh = bat.bmsConnected && bat.bmsIsFresh
        let bmsSoc = bmsFresh ? bat.bmsSocPercent : nil
        let vehicleSoc = bat.vehicleBleConnected ? bat.vehicleSocPercent : nil
        return HStack(spacing: 8) {
            Image(systemName: "battery.75percent")
                .font(.caption.weight(.semibold))
                .foregroundStyle(bmsFresh ? .green : (vehicleSoc != nil ? .blue : .secondary))
            if let bmsSoc {
                Text("彦阳 BMS \(bmsSoc)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            } else if let vehicleSoc {
                Text("原车电量 \(vehicleSoc)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            } else {
                Text("未连接有效电量源")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let wh = base.weightedWhPerKm {
                Text(String(format: "%@ %.1f Wh/km", base.scope.displayLabel, wh))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("暂无历史能耗基线")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Formatting Helpers

    private func metricCell(title: String, primary: String, secondary: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(primary)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(secondary)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func statusColor(_ p: NavigationEnergyPrediction) -> Color {
        guard p.isAvailable, let soc = p.arrivalSocPercent else { return .secondary }
        if !p.canReachDestination || soc < 10.0 { return .red }
        if soc <= 20.0 { return .orange }
        return .green
    }

    private func arrivalPrimaryText(_ p: NavigationEnergyPrediction) -> String {
        guard let soc = p.arrivalSocPercent else { return "--" }
        if !p.canReachDestination {
            return "不足 (-\(Int(abs(soc).rounded()))%)"
        }
        let prefix = p.confidence == .low ? "~" : ""
        return "\(prefix)\(Int(soc.rounded()))%"
    }

    private func arrivalSecondaryText(_ p: NavigationEnergyPrediction) -> String {
        if !p.canReachDestination, let shortKm = p.shortfallKm {
            return String(format: "缺约 %.1f km", shortKm)
        }
        if let lo = p.arrivalSocLowPercent, let hi = p.arrivalSocHighPercent, !p.isArrived {
            return "\(Int(max(0, lo).rounded()))%~\(Int(max(0, hi).rounded()))%"
        }
        return p.arrivalRemainingWh.map { "\(Int(max(0, $0).rounded())) Wh" } ?? "--"
    }

    private func roundTripPrimaryText(_ p: NavigationEnergyPrediction) -> String {
        guard let rt = p.roundTripArrivalSocPercent else {
            return p.roundTripMode == .unavailableAfterReroute ? "偏航暂停" : "--"
        }
        let isReroutedEst = p.roundTripMode == .reroutedOriginalBaselineEstimate
        if !p.canCompleteRoundTrip {
            return isReroutedEst ? "返程不足(估)" : "返程不足"
        }
        let prefix = (p.confidence == .low || isReroutedEst) ? "~" : ""
        return "\(prefix)\(Int(rt.rounded()))%"
    }

    private func roundTripSecondaryText(_ p: NavigationEnergyPrediction) -> String {
        switch p.roundTripMode {
        case .exactInitialRoute:
            return String(format: "共 %.1f km", p.roundTripDistanceKm)
        case .reroutedOriginalBaselineEstimate:
            return String(format: "按原路线估算 %.1f km", p.roundTripDistanceKm)
        case .unavailableAfterReroute:
            return "偏航无原基准"
        case .unavailable:
            return "缺少路线基准"
        }
    }

    private func roundTripTint(_ p: NavigationEnergyPrediction) -> Color {
        guard p.roundTripArrivalSocPercent != nil else { return .secondary }
        if !p.canCompleteRoundTrip { return .orange }
        return p.roundTripMode == .reroutedOriginalBaselineEstimate ? .orange : .green
    }
}
#endif
