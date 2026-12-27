// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

// MARK: - Shared Styling Helper for Manual Marker Kinds

extension TripManualMarkerKind {
    var accentColor: Color {
        switch self {
        case .general: return .pink
        case .roadHazard: return .orange
        case .vehicleAnomaly: return .red
        case .testStart: return .green
        case .testEnd: return .indigo
        case .scenic: return .teal
        }
    }
}

// MARK: - 1. Live Ride One-Tap Manual Marker Control + 6-Kind Preset Menu

/// 骑行进行中极简打点控件（挂载于仪表首页与全屏仪表安全区，零弹窗、单点即记、防连点去抖）
struct LiveRideManualMarkerControl: View {
    @ObservedObject var controller: DashboardController
    @ObservedObject var customStore: CustomFeatureStore
    var compactGlassStyle: Bool = false
    var onFeedback: (String, Bool) -> Void

    var body: some View {
        HStack(spacing: 4) {
            // Single-tap immediate `.general` marker (zero modal, zero typing)
            Button {
                recordLiveMarker(kind: .general)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.caption.weight(.semibold))
                    Text("打点")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(compactGlassStyle ? .white : .pink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    compactGlassStyle ? Color.pink.opacity(0.85) : Color.pink.opacity(0.14),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)

            // Quick 6-preset picker menu
            Menu {
                ForEach(TripManualMarkerKind.allCases) { kind in
                    Button {
                        recordLiveMarker(kind: kind)
                    } label: {
                        Label(kind.displayName, systemImage: kind.symbolName)
                    }
                }
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(compactGlassStyle ? .white.opacity(0.9) : .pink)
                    .padding(6)
                    .background(
                        compactGlassStyle ? Color.black.opacity(0.55) : Color.pink.opacity(0.12),
                        in: Circle()
                    )
            }
        }
    }

    private func recordLiveMarker(kind: TripManualMarkerKind) {
        guard !controller.isDemoMode else {
            onFeedback("模拟预览模式不记录真实打点", false)
            return
        }
        guard let sessionId = CustomRideSessionHub.shared.currentSessionId, !sessionId.isEmpty else {
            onFeedback("当前未开始骑行记录，骑行中可随时打点", false)
            return
        }

        let overlay = CustomRideSessionHub.shared.currentOverlaySnapshot()
        let speedKmh: Double? = {
            if let bleSpeed = controller.bleTelemetry.speedKmh, controller.bleState.isConnected, bleSpeed.isFinite, bleSpeed >= 0 {
                return bleSpeed * customStore.hallSpeedMultiplier
            }
            return nil
        }()
        let powerWatts: Double? = {
            if overlay.bmsIsFresh, let p = overlay.bmsTelemetry?.dischargePowerWatts, p.isFinite {
                return p
            }
            if let p = controller.bleTelemetry.powerWatts, controller.bleState.isConnected, p.isFinite {
                return p
            }
            return nil
        }()
        let currentA: Double? = overlay.bmsIsFresh ? overlay.bmsTelemetry?.currentAmps : nil
        let voltageV: Double? = overlay.bmsIsFresh ? overlay.bmsTelemetry?.packVoltageVolts : nil
        let socPct: Int? = {
            if overlay.bmsIsFresh, let s = overlay.bmsTelemetry?.socPercent { return s }
            if controller.bleState.isConnected, let s = controller.bleTelemetry.batteryPercent { return s }
            return nil
        }()

        // Capture valid GPS strictly without fabricating (0, 0)
        var lat: Double? = nil
        var lon: Double? = nil
        if let loc = CustomRideSessionHub.shared.currentLiveCoordinate(),
           TripGeoMath.isValidCoordinate(latitude: loc.latitude, longitude: loc.longitude) {
            lat = loc.latitude
            lon = loc.longitude
        }

        let feedback = onFeedback
        let storeRef = customStore
        TripManualMarkerStore.shared.addLiveMarkerAsync(
            rideSessionId: sessionId,
            kind: kind,
            createdAt: Date().timeIntervalSince1970,
            elapsedSec: CustomRideSessionHub.shared.currentSessionDurationSec,
            latitude: lat,
            longitude: lon,
            speedKmh: speedKmh,
            powerWatts: powerWatts,
            currentA: currentA,
            voltageV: voltageV,
            socPercent: socPct,
            note: nil
        ) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let created):
                    storeRef.bumpManualMarkersRevision()
                    feedback("已打点：\(created.kind.displayName)", true)
                case .failure(let error):
                    feedback(error.localizedDescription, false)
                }
            }
        }
    }
}

/// Lightweight non-blocking toast pill for live marker feedback
struct TripManualMarkerToastBanner: View {
    let message: String
    let isSuccess: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isSuccess ? "checkmark.circle.fill" : "info.circle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(isSuccess ? .green : .orange)
            Text(message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.78), in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

// MARK: - 2. Trip Detail Manual Markers Management & Dual-Marker-to-Range Card

/// 行程详情页手动打点管理卡片（支持查看、跳转游标、新增历史打点、编辑备注/类型、删除、双标记一键区间分析）
struct TripDetailManualMarkersCard: View {
    let trip: RecordedTrip
    let markers: [TripManualMarker]
    @Binding var selectedTimestamp: TimeInterval?
    let onMarkersChanged: () -> Void
    let onApplyRangeFromMarkers: (ClosedRange<TimeInterval>) -> Void

    @State private var isExpanded: Bool = true
    @State private var checkedMarkerIds: [String] = []
    @State private var showAddHistoricalSheet: Bool = false
    @State private var editingMarker: TripManualMarker? = nil
    @State private var errorAlertMessage: String? = nil

    private var tripStartTs: TimeInterval {
        trip.trackPoints.first?.timestamp ?? trip.summary.startedAt
    }

    private var canApplyDualMarkerRange: Bool {
        guard checkedMarkerIds.count == 2,
              let m1 = markers.first(where: { $0.id == checkedMarkerIds[0] }),
              let m2 = markers.first(where: { $0.id == checkedMarkerIds[1] }) else {
            return false
        }
        return TripManualMarkerStore.rangeFromMarkers(m1, m2) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack {
                    CustomCardHeader(
                        title: "手动打点记录",
                        systemImage: "mappin.and.ellipse",
                        trailingText: "\(markers.count) 个",
                        tint: .pink
                    )
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                HStack(spacing: 8) {
                    Button {
                        showAddHistoricalSheet = true
                    } label: {
                        Label("在当前游标新增打点", systemImage: "plus.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(trip.trackPoints.isEmpty)

                    Spacer()

                    if checkedMarkerIds.count == 2 {
                        Button {
                            applyDualMarkerRange()
                        } label: {
                            Label("以此两标记做区间分析", systemImage: "selection.pin.in.out")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .controlSize(.small)
                        .disabled(!canApplyDualMarkerRange)
                    } else if !markers.isEmpty {
                        Text("勾选 2 个标记可做区间分析")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if markers.isEmpty {
                    Text("本趟暂无手动打点。骑行中可一键打点，或拖动上方遥测曲线后点击「在当前游标新增打点」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(markers) { marker in
                        markerRow(marker)
                    }
                }
            }
        }
        .padding(14)
        .customNativeCard()
        .sheet(isPresented: $showAddHistoricalSheet) {
            TripManualMarkerEditorSheet(
                title: "新增历史打点",
                initialKind: .general,
                initialNote: "",
                onSave: { kind, note in
                    addHistoricalMarkerAtCursor(kind: kind, note: note)
                }
            )
        }
        .sheet(item: $editingMarker) { marker in
            TripManualMarkerEditorSheet(
                title: "编辑手动打点",
                initialKind: marker.kind,
                initialNote: marker.note ?? "",
                onSave: { kind, note in
                    TripManualMarkerStore.shared.updateMarkerAsync(
                        id: marker.id,
                        kind: kind,
                        note: .some(note)
                    ) { result in
                        DispatchQueue.main.async {
                            switch result {
                            case .success:
                                onMarkersChanged()
                            case .failure(let error):
                                errorAlertMessage = error.localizedDescription
                            }
                        }
                    }
                },
                onDelete: {
                    TripManualMarkerStore.shared.deleteMarkerAsync(id: marker.id) { result in
                        DispatchQueue.main.async {
                            switch result {
                            case .success:
                                checkedMarkerIds.removeAll { $0 == marker.id }
                                onMarkersChanged()
                            case .failure(let error):
                                errorAlertMessage = error.localizedDescription
                            }
                        }
                    }
                }
            )
        }
        .alert(
            "打点操作失败",
            isPresented: Binding(
                get: { errorAlertMessage != nil },
                set: { if !$0 { errorAlertMessage = nil } }
            )
        ) {
            Button("知道了", role: .cancel) { errorAlertMessage = nil }
        } message: {
            Text(errorAlertMessage ?? "")
        }
    }

    private func markerRow(_ marker: TripManualMarker) -> some View {
        let isChecked = checkedMarkerIds.contains(marker.id)
        let elapsed = marker.elapsedSec ?? max(0, marker.createdAt - tripStartTs)
        let telemetryLine = buildTelemetrySummary(marker)

        return HStack(alignment: .top, spacing: 8) {
            Button {
                toggleCheck(marker.id)
            } label: {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(isChecked ? .indigo : .secondary)
                    .padding(.top, 2)
            }
            .buttonStyle(.plain)

            Button {
                selectedTimestamp = marker.createdAt
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: marker.kind.symbolName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(marker.kind.accentColor)
                        Text(marker.kind.displayName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Text(TripHistoryView.formatDuration(elapsed))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if marker.isHistoricalManual {
                            Text("后补")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.16), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    if !telemetryLine.isEmpty {
                        Text(telemetryLine)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let note = marker.note, !note.isEmpty {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.primary)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                editingMarker = marker
            } label: {
                Image(systemName: "pencil.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(9)
        .background(
            isChecked ? Color.indigo.opacity(0.10) : Color(uiColor: .tertiarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }

    private func toggleCheck(_ id: String) {
        if let idx = checkedMarkerIds.firstIndex(of: id) {
            checkedMarkerIds.remove(at: idx)
        } else {
            if checkedMarkerIds.count >= 2 {
                checkedMarkerIds.removeFirst()
            }
            checkedMarkerIds.append(id)
        }
    }

    private func applyDualMarkerRange() {
        guard checkedMarkerIds.count == 2,
              let m1 = markers.first(where: { $0.id == checkedMarkerIds[0] }),
              let m2 = markers.first(where: { $0.id == checkedMarkerIds[1] }),
              let pair = TripManualMarkerStore.rangeFromMarkers(m1, m2) else {
            return
        }
        onApplyRangeFromMarkers(pair.startTimestamp...pair.endTimestamp)
    }

    private func addHistoricalMarkerAtCursor(kind: TripManualMarkerKind, note: String) {
        let targetTs = selectedTimestamp ?? {
            guard !trip.trackPoints.isEmpty else { return trip.summary.startedAt }
            return trip.trackPoints[trip.trackPoints.count / 2].timestamp
        }()
        let nearest = trip.trackPoints.min(by: { abs($0.timestamp - targetTs) < abs($1.timestamp - targetTs) })
        let lat: Double? = (nearest?.hasValidCoordinate == true) ? nearest?.latitude : nil
        let lon: Double? = (nearest?.hasValidCoordinate == true) ? nearest?.longitude : nil
        let spd: Double? = nearest?.validSpeedKmh
        let elapsed = max(0, targetTs - tripStartTs)

        TripManualMarkerStore.shared.addHistoricalMarkerAsync(
            tripId: trip.id,
            kind: kind,
            createdAt: targetTs,
            elapsedSec: elapsed,
            latitude: lat,
            longitude: lon,
            speedKmh: spd,
            powerWatts: nearest?.powerWatts,
            currentA: nearest?.currentA,
            voltageV: nearest?.voltageV,
            socPercent: nearest?.socPercent,
            note: note
        ) { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    selectedTimestamp = targetTs
                    onMarkersChanged()
                case .failure(let error):
                    errorAlertMessage = error.localizedDescription
                }
            }
        }
    }

    private func buildTelemetrySummary(_ m: TripManualMarker) -> String {
        var parts: [String] = []
        if let s = m.speedKmh { parts.append(String(format: "%.1f km/h", s)) }
        if let p = m.powerWatts { parts.append("\(Int(p.rounded())) W") }
        if let v = m.voltageV { parts.append(String(format: "%.1f V", v)) }
        if let soc = m.socPercent { parts.append("SOC \(soc)%") }
        if !m.hasValidCoordinate { parts.append("无 GPS") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Marker Add / Edit Sheet

private struct TripManualMarkerEditorSheet: View {
    let title: String
    @State var selectedKind: TripManualMarkerKind
    @State var noteText: String
    let onSave: (TripManualMarkerKind, String) -> Void
    var onDelete: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    init(
        title: String,
        initialKind: TripManualMarkerKind,
        initialNote: String,
        onSave: @escaping (TripManualMarkerKind, String) -> Void,
        onDelete: (() -> Void)? = nil
    ) {
        self.title = title
        self._selectedKind = State(initialValue: initialKind)
        self._noteText = State(initialValue: initialNote)
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("标记类型") {
                    Picker("预设类型", selection: $selectedKind) {
                        ForEach(TripManualMarkerKind.allCases) { kind in
                            Label(kind.displayName, systemImage: kind.symbolName).tag(kind)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("备注（可选）") {
                    TextField("补充路况、异常现象或测试说明…", text: $noteText, axis: .vertical)
                        .lineLimit(2...5)
                }

                if let onDelete {
                    Section {
                        Button("删除此标记", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(selectedKind, noteText)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - 3. Playback View Read-Only Manual Marker Strip

/// 回放页只读手动标记快捷跳转条（点击直接 seek 到标记对应时间点，零侵入真实仪表回放引擎）
struct TripPlaybackManualMarkerStrip: View {
    let markers: [TripManualMarker]
    let tripStartTimestamp: TimeInterval
    let totalDurationSec: TimeInterval
    let onSeekElapsed: (TimeInterval) -> Void

    var body: some View {
        if !markers.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                // Visual dots aligned to timeline proportion
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.18))
                            .frame(height: 4)
                        ForEach(markers) { marker in
                            let elapsed = marker.elapsedSec ?? max(0, marker.createdAt - tripStartTimestamp)
                            let frac = totalDurationSec > 0 ? min(1.0, max(0.0, elapsed / totalDurationSec)) : 0.0
                            Circle()
                                .fill(marker.kind.accentColor)
                                .frame(width: 8, height: 8)
                                .offset(x: max(0, geo.size.width * CGFloat(frac) - 4))
                        }
                    }
                }
                .frame(height: 10)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(markers) { marker in
                            let elapsed = marker.elapsedSec ?? max(0, marker.createdAt - tripStartTimestamp)
                            Button {
                                onSeekElapsed(elapsed)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: marker.kind.symbolName)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(marker.kind.accentColor)
                                    Text(marker.kind.displayName)
                                        .font(.caption2.weight(.semibold))
                                    Text(TripHistoryView.formatDuration(elapsed))
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(marker.kind.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 4. Unassigned Manual Markers Banner & Management Sheet (P2-01)

/// 常驻未归属打点提醒横幅（展示于历史行程与撤销编辑页顶部，重启后依然可见）
struct UnassignedManualMarkersBanner: View {
    let count: Int
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: "mappin.slash.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("未归属打点（\(count)）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("撤销行程编辑后保留的打点，点击查看、重新归属或删除")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }
}

/// 未归属打点管理页（支持查看时间/类型/备注/遥测摘要、重新归属至任意正式行程、或删除）
struct UnassignedManualMarkersSheetView: View {
    @ObservedObject var customStore: CustomFeatureStore
    @Environment(\.dismiss) private var dismiss

    @State private var markerPendingReassign: TripManualMarker? = nil
    @State private var errorAlertMessage: String? = nil

    private var unassignedMarkers: [TripManualMarker] {
        _ = customStore.manualMarkersRevision
        return TripManualMarkerStore.shared.unassignedMarkers()
    }

    var body: some View {
        NavigationStack {
            List {
                if unassignedMarkers.isEmpty {
                    Section {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                            Text("已全部处理完毕，暂无未归属打点。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                } else {
                    Section {
                        Text("以下打点在撤销合并或拆分时无法唯一归属到原始行程，已安全保留。您可将其重新归属到任意正式行程，或直接删除。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("未归属打点（\(unassignedMarkers.count)）") {
                        ForEach(unassignedMarkers) { marker in
                            unassignedMarkerRow(marker)
                        }
                    }
                }
            }
            .navigationTitle("未归属打点管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $markerPendingReassign) { marker in
                UnassignedMarkerTripPickerSheet(
                    marker: marker,
                    trips: customStore.recordedTrips,
                    onSelectTrip: { trip in
                        reassignMarker(marker, to: trip)
                    }
                )
            }
            .alert(
                "操作失败",
                isPresented: Binding(
                    get: { errorAlertMessage != nil },
                    set: { if !$0 { errorAlertMessage = nil } }
                )
            ) {
                Button("知道了", role: .cancel) { errorAlertMessage = nil }
            } message: {
                Text(errorAlertMessage ?? "")
            }
        }
    }

    private func unassignedMarkerRow(_ marker: TripManualMarker) -> some View {
        let telemetryLine = buildTelemetrySummary(marker)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: marker.kind.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(marker.kind.accentColor)
                Text(marker.kind.displayName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(TripHistoryView.formatDateHeader(marker.createdAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !telemetryLine.isEmpty {
                Text(telemetryLine)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let note = marker.note, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.primary)
            }

            HStack(spacing: 8) {
                Button {
                    markerPendingReassign = marker
                } label: {
                    Label("重新归属", systemImage: "arrow.uturn.right.circle")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
                .disabled(customStore.recordedTrips.isEmpty)

                Button(role: .destructive) {
                    deleteMarker(marker)
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    private func reassignMarker(_ marker: TripManualMarker, to trip: RecordedTrip) {
        TripManualMarkerStore.shared.reassignMarkerAsync(id: marker.id, toTripId: trip.id) { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    customStore.bumpManualMarkersRevision()
                case .failure(let err):
                    errorAlertMessage = err.localizedDescription
                }
            }
        }
    }

    private func deleteMarker(_ marker: TripManualMarker) {
        TripManualMarkerStore.shared.deleteMarkerAsync(id: marker.id) { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    customStore.bumpManualMarkersRevision()
                case .failure(let err):
                    errorAlertMessage = err.localizedDescription
                }
            }
        }
    }

    private func buildTelemetrySummary(_ m: TripManualMarker) -> String {
        var parts: [String] = []
        if let s = m.speedKmh { parts.append(String(format: "%.1f km/h", s)) }
        if let p = m.powerWatts { parts.append("\(Int(p.rounded())) W") }
        if let v = m.voltageV { parts.append(String(format: "%.1f V", v)) }
        if let soc = m.socPercent { parts.append("SOC \(soc)%") }
        if !m.hasValidCoordinate { parts.append("无 GPS") }
        return parts.joined(separator: " · ")
    }
}

private struct UnassignedMarkerTripPickerSheet: View {
    let marker: TripManualMarker
    let trips: [RecordedTrip]
    let onSelectTrip: (RecordedTrip) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if trips.isEmpty {
                    Text("当前没有可归属的正式行程。")
                        .foregroundStyle(.secondary)
                } else {
                    Section("选择目标行程") {
                        ForEach(trips) { trip in
                            Button {
                                onSelectTrip(trip)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(TripHistoryView.formatDateHeader(trip.summary.startedAt))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(String(
                                        format: "%.2f km · %@",
                                        trip.summary.distanceKm,
                                        TripHistoryView.formatDuration(trip.summary.durationSec)
                                    ))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("重新归属打点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
#endif
