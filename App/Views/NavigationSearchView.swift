import NavHUDCore
import SwiftUI

/// 高德「Web服务」电动自行车骑行导航控制页（iOS 原生 InsetGrouped 风格，完美适配浅色/深色模式）
struct NavigationSearchView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var isEditingAmapKey = false

    var body: some View {
        NavigationStack {
            List {
                // 1. 当前导航状态区（独立 4Hz 节流观察，滚动零整页重绘）
                if coordinator.isNavigating, let dest = coordinator.activeRouteDestinationName {
                    ActiveNavStatusSection(
                        destinationName: dest,
                        metricsStore: coordinator.metricsStore,
                        onStop: { coordinator.stopNavigation() }
                    )
                }

                // 1.5 出发前备选路线对比与选择（最多 3 条）
                if let pending = coordinator.pendingDestination {
                    RouteCandidatesSection(
                        destination: pending,
                        modeTitle: coordinator.settings.cyclingRouteMode.title,
                        isLoading: coordinator.isLoadingCandidateRoutes,
                        routes: coordinator.candidateRoutes,
                        selectedIndex: coordinator.selectedCandidateRouteIndex,
                        onSelect: { coordinator.selectCandidateRoute(index: $0) },
                        onConfirm: { _ = coordinator.confirmCandidateRouteSelection() },
                        onReset: { coordinator.clearNavigationCandidates() }
                    )
                }

                // 2. 骑行与显示偏好
                Section("骑行与显示偏好") {
                    Picker("路线模式", selection: $coordinator.settings.cyclingRouteMode) {
                        ForEach(CyclingRouteMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("HUD 导航样式", selection: $coordinator.settings.navDisplayMode) {
                        ForEach(NavDisplayMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("仪表左上角导航窗（全 21 套主题统一开关）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("仪表左上角导航窗", selection: $coordinator.settings.navWindowMode) {
                            ForEach(HUDNavWindowMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)
                }

                // 3. 目的地搜索与联想结果
                Section("目的地搜索（电动自行车路径规划）") {
                    HStack(spacing: 10) {
                        TextField("输入目的地名称或地址", text: $coordinator.searchQuery)
                            .textContentType(.location)
                            .submitLabel(.search)
                            .onSubmit {
                                coordinator.performPOISearch()
                            }

                        if coordinator.isSearchingPOI {
                            ProgressView()
                        } else {
                            Button("搜索") {
                                coordinator.performPOISearch()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }

                    if let banner = coordinator.navStatusBanner {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }

                    ForEach(coordinator.searchResults) { tip in
                        Button {
                            coordinator.previewNavigationRoutes(to: tip)
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tip.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    let detail = [tip.district, tip.address].filter { !$0.isEmpty }.joined(separator: " · ")
                                    if !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text("选路")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.blue)
                                Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }

                // 4. 最近目的地
                if !coordinator.recentDestinations.isEmpty {
                    Section("最近目的地") {
                        ForEach(coordinator.recentDestinations) { recent in
                            Button {
                                coordinator.previewNavigationRoutes(to: recent)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(recent.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        if !recent.address.isEmpty {
                                            Text(recent.address)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Text("选路")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }

                // 5. 高德 Web 服务 Key 配置（无 SecureField，彻底杜绝 iPhone 保存密码弹窗）
                Section {
                    if isEditingAmapKey || coordinator.amapKeyInput.isEmpty {
                        TextField("粘贴高德「Web服务」Key", text: $coordinator.amapKeyInput)
                            .textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline.monospaced())

                        Button {
                            isEditingAmapKey = false
                            coordinator.saveAndVerifyAmapKey()
                        } label: {
                            HStack(spacing: 8) {
                                if coordinator.isVerifyingKey {
                                    ProgressView()
                                } else {
                                    Image(systemName: "checkmark.shield.fill")
                                }
                                Text("保存并校验高德 Key")
                            }
                        }
                        .disabled(coordinator.isVerifyingKey)
                    } else {
                        HStack {
                            Text(DiagnosticDoctor.maskKey(coordinator.amapKeyInput))
                                .font(.subheadline.monospaced())
                                .foregroundStyle(.primary)
                            Spacer()
                            Button("修改 Key") {
                                isEditingAmapKey = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    Text(coordinator.amapKeyStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("高德「Web服务」Key 配置")
                } footer: {
                    Text("请在高德开放平台申请「Web服务」Key（切勿选 iOS/JS 平台），IP 白名单留空。连九号无网热点时自动走蜂窝流量，弱网无缝切战术雷达。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("导航")
            .navigationBarTitleDisplayMode(.large)
        }
    }
}

private struct ActiveNavStatusSection: View {
    let destinationName: String
    @ObservedObject var metricsStore: LiveMetricsStore
    let onStop: () -> Void

    var body: some View {
        let m = metricsStore.metrics
        Section("正在导航") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "location.north.circle.fill")
                        .foregroundStyle(.blue)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(destinationName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text(m.navTurnSummary.isEmpty ? "正在规划前方路口…" : m.navTurnSummary)
                            .font(.subheadline)
                            .foregroundStyle(.blue)
                    }
                    Spacer()
                }

                HStack {
                    Text(m.navRemainingSummary)
                    Text("·")
                    Text(m.navETASummary)
                    Spacer()
                    Button("结束导航", role: .destructive, action: onStop)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }
}

/// 出发前备选路线对比与确认区（支持最多 3 条路线 + 零 API 成本矢量对比图）
private struct RouteCandidatesSection: View {
    let destination: RecentDestination
    let modeTitle: String
    let isLoading: Bool
    let routes: [NavRoute]
    let selectedIndex: Int
    let onSelect: (Int) -> Void
    let onConfirm: () -> Void
    let onReset: () -> Void

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "mappin.and.ellipse")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(destination.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if !destination.address.isEmpty {
                        Text(destination.address)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text(modeTitle)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.blue.opacity(0.14), in: Capsule())
                    .foregroundStyle(.blue)
            }

            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在规划\(modeTitle)路线（最多 3 条方案）…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else if !routes.isEmpty {
                let safeIdx = max(0, min(routes.count - 1, selectedIndex))
                let labels = NavRoute.assignCandidateLabels(for: routes)

                RouteOptionsOverviewMap(routes: routes, selectedIndex: safeIdx)
                    .frame(height: 152)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))

                ForEach(Array(routes.enumerated()), id: \.offset) { idx, route in
                    let isSelected = idx == safeIdx
                    Button {
                        onSelect(idx)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(idx + 1)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .frame(width: 22, height: 22)
                                .background(isSelected ? Color.blue : Color.secondary.opacity(0.22), in: Circle())
                                .foregroundStyle(isSelected ? .white : .primary)
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(labels[idx])
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            (isSelected ? Color.blue : Color.secondary).opacity(0.16),
                                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        )
                                        .foregroundStyle(isSelected ? .blue : .secondary)

                                    Text(Self.formatDuration(route.totalDurationSeconds))
                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                        .foregroundStyle(.primary)

                                    Text("· \(Self.formatDistance(route.totalDistanceMeters))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                let meta = Self.routeMetaLine(route)
                                if !meta.isEmpty {
                                    Text(meta)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.body)
                                .foregroundStyle(isSelected ? .blue : Color.secondary.opacity(0.45))
                                .padding(.top, 2)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onConfirm) {
                    HStack(spacing: 6) {
                        Image(systemName: "location.north.fill")
                        Text(routes.count > 1 ? "开始导航（方案 \(safeIdx + 1)）" : "开始导航")
                            .fontWeight(.bold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
            }
        } header: {
            HStack {
                Text(routes.count > 1 ? "选择路线方案（共 \(routes.count) 条）" : "路线方案确认")
                Spacer()
                Button("重新选点", action: onReset)
                    .font(.caption)
                    .textCase(nil)
            }
        }
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let mins = max(1, Int((seconds / 60.0).rounded()))
        if mins >= 60 {
            let h = mins / 60
            let m = mins % 60
            return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分钟"
        }
        return "\(mins) 分钟"
    }

    private static func formatDistance(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        return "\(max(1, Int(meters.rounded()))) m"
    }

    private static func routeMetaLine(_ route: NavRoute) -> String {
        var parts: [String] = []
        if let lights = route.trafficLightsCount {
            parts.append("红绿灯 \(lights) 个")
        }
        let roads = route.viaRoadsSummary
        if !roads.isEmpty {
            parts.append("途经 \(roads)")
        }
        return parts.joined(separator: " · ")
    }
}

/// 零 API 成本矢量对比预览图：将 1~3 条候选路线等比投影到战术网格画布并标注分离序号
private struct RouteOptionsOverviewMap: View {
    let routes: [NavRoute]
    let selectedIndex: Int

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            ctx.fill(
                Path(roundedRect: rect, cornerRadius: 12),
                with: .color(Color(red: 0.05, green: 0.08, blue: 0.13))
            )

            // 战术网格
            var gridPath = Path()
            let cols = 6
            let rows = 4
            for i in 1..<cols {
                let x = size.width * CGFloat(i) / CGFloat(cols)
                gridPath.move(to: CGPoint(x: x, y: 0))
                gridPath.addLine(to: CGPoint(x: x, y: size.height))
            }
            for j in 1..<rows {
                let y = size.height * CGFloat(j) / CGFloat(rows)
                gridPath.move(to: CGPoint(x: 0, y: y))
                gridPath.addLine(to: CGPoint(x: size.width, y: y))
            }
            ctx.stroke(gridPath, with: .color(.white.opacity(0.06)), lineWidth: 0.8)

            let sampled = routes.map { $0.sampledOverviewPoints(maxPoints: 140) }
            let allPoints = sampled.flatMap { $0 }
            guard let firstPt = allPoints.first else { return }

            var minLat = firstPt.latitude
            var maxLat = firstPt.latitude
            var minLng = firstPt.longitude
            var maxLng = firstPt.longitude
            for p in allPoints {
                minLat = min(minLat, p.latitude)
                maxLat = max(maxLat, p.latitude)
                minLng = min(minLng, p.longitude)
                maxLng = max(maxLng, p.longitude)
            }
            let midLat = (minLat + maxLat) * 0.5
            let cosLat = max(0.15, cos(midLat * .pi / 180.0))
            let spanX = max(1e-5, (maxLng - minLng) * cosLat)
            let spanY = max(1e-5, maxLat - minLat)
            let pad: CGFloat = 22.0
            let availW = max(10.0, size.width - pad * 2.0)
            let availH = max(10.0, size.height - pad * 2.0)
            let scale = min(availW / CGFloat(spanX), availH / CGFloat(spanY))
            let offsetX = (size.width - CGFloat(spanX) * scale) * 0.5
            let offsetY = (size.height - CGFloat(spanY) * scale) * 0.5

            func project(_ pt: GeoCoordinate) -> CGPoint {
                let x = offsetX + CGFloat((pt.longitude - minLng) * cosLat) * scale
                let y = offsetY + CGFloat(maxLat - pt.latitude) * scale
                return CGPoint(x: x, y: y)
            }

            let projected = sampled.map { $0.map(project) }
            let safeSel = max(0, min(projected.count - 1, selectedIndex))
            let accent = Color(red: 0.22, green: 0.72, blue: 1.0)

            // 先绘制未选中路线
            for (idx, pts) in projected.enumerated() where idx != safeSel && pts.count >= 2 {
                var path = Path()
                path.addLines(pts)
                ctx.stroke(
                    path,
                    with: .color(Color(red: 0.56, green: 0.67, blue: 0.80).opacity(0.45)),
                    style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round)
                )
            }

            // 再绘制选中路线（外发光 + 主线）
            if safeSel < projected.count, projected[safeSel].count >= 2 {
                var selPath = Path()
                selPath.addLines(projected[safeSel])
                ctx.stroke(
                    selPath,
                    with: .color(accent.opacity(0.28)),
                    style: StrokeStyle(lineWidth: 8.0, lineCap: .round, lineJoin: .round)
                )
                ctx.stroke(
                    selPath,
                    with: .color(accent),
                    style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round)
                )
            }

            // 起终点标记
            if let startPt = projected[safeSel].first {
                let r: CGFloat = 5.0
                let dot = Path(ellipseIn: CGRect(x: startPt.x - r, y: startPt.y - r, width: r * 2, height: r * 2))
                ctx.fill(dot, with: .color(.green))
                ctx.stroke(dot, with: .color(.white), lineWidth: 1.5)
            }
            if let endPt = projected[safeSel].last {
                let r: CGFloat = 5.0
                let dot = Path(ellipseIn: CGRect(x: endPt.x - r, y: endPt.y - r, width: r * 2, height: r * 2))
                ctx.fill(dot, with: .color(.red))
                ctx.stroke(dot, with: .color(.white), lineWidth: 1.5)
            }

            // 多条路线时绘制 1/2/3 分离锚点编号
            if projected.count > 1 {
                let order = projected.indices.filter { $0 != safeSel } + [safeSel]
                for idx in order {
                    let pts = projected[idx]
                    guard pts.count >= 2 else { continue }
                    let anchor = bestSeparatedPoint(for: idx, in: projected)
                    let isSel = idx == safeSel
                    let r: CGFloat = isSel ? 9.5 : 8.0
                    let circle = Path(ellipseIn: CGRect(x: anchor.x - r, y: anchor.y - r, width: r * 2, height: r * 2))
                    ctx.fill(circle, with: .color(isSel ? accent : Color(red: 0.16, green: 0.22, blue: 0.30)))
                    ctx.stroke(circle, with: .color(.white.opacity(isSel ? 0.95 : 0.45)), lineWidth: 1.2)
                    let label = Text("\(idx + 1)")
                        .font(.system(size: isSel ? 10 : 9, weight: .bold, design: .rounded))
                        .foregroundColor(isSel ? .black : .white.opacity(0.85))
                    ctx.draw(label, at: anchor)
                }
            }
        }
    }

    private func bestSeparatedPoint(for routeIndex: Int, in projected: [[CGPoint]]) -> CGPoint {
        let pts = projected[routeIndex]
        guard pts.count >= 3 else { return pts[pts.count / 2] }
        let startIdx = max(1, pts.count / 5)
        let endIdx = min(pts.count - 2, pts.count * 4 / 5)
        var bestPt = pts[pts.count / 2]
        var bestMinDistSq: CGFloat = -1
        for i in startIdx...endIdx {
            let p = pts[i]
            var minDistSq = CGFloat.greatestFiniteMagnitude
            for (otherIdx, otherPts) in projected.enumerated() where otherIdx != routeIndex {
                for q in otherPts {
                    let dx = p.x - q.x
                    let dy = p.y - q.y
                    let d2 = dx * dx + dy * dy
                    if d2 < minDistSq { minDistSq = d2 }
                }
            }
            if minDistSq > bestMinDistSq {
                bestMinDistSq = minDistSq
                bestPt = p
            }
        }
        return bestPt
    }
}
