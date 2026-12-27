// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import Combine
import CoreGraphics
import MapKit
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Dedicated offline replay view-model that renders real dashboard themes on an isolated
/// background serial queue with latest-frame-wins coalescing and zero coupling to live vehicle state.
@MainActor
final class TripDashboardReplayViewModel: ObservableObject {
    @Published var renderedImage: CGImage?
    @Published var availableThemes: [AnyThemeDescriptor] = []
    @Published var selectedTheme: ThemeSelection = .builtin(DashboardTheme.allCases[0])
    @Published var showPowerWaveform: Bool = true
    @Published var lightAppearanceOverride: Bool? = nil // nil = follow theme default

    let session: RideDashboardReplaySession
    private let renderQueue = DispatchQueue(label: "NinebotDash.offlineReplay", qos: .userInitiated)
    private let stateLock = NSLock()
    private var pendingRequest: RenderRequest?
    private var isRendering: Bool = false
    private var lastCompletedKey: RenderKey?

    private struct RenderKey: Equatable {
        let elapsedBucket: Int64 // 20ms buckets (50Hz ceiling)
        let selection: ThemeSelection
        let showPowerWaveform: Bool
        let lightAppearanceOverride: Bool?
    }

    private struct RenderRequest {
        let elapsedSec: TimeInterval
        let selection: ThemeSelection
        let showPowerWaveform: Bool
        let lightAppearanceOverride: Bool?
        let key: RenderKey
    }

    init(trip: RecordedTrip, initialSelection: ThemeSelection? = nil) {
        let isolatedHotStore = HotThemeStore()
        _ = CustomPreinstalledThemeInstaller.installBundledIfNeeded(into: isolatedHotStore)
        let replaySession = RideDashboardReplaySession(trip: trip, hotThemeStore: isolatedHotStore)
        self.session = replaySession
        let themes = replaySession.availableThemes()
        self.availableThemes = themes

        if let initialSelection {
            self.selectedTheme = replaySession.resolveSelection(initialSelection)
        } else if let twinDial = themes.first(where: { $0.id == "hot.ninebotdash9hao.classic_twin_dial" }) {
            self.selectedTheme = twinDial.selection
        } else if let first = themes.first {
            self.selectedTheme = first.selection
        }
    }

    var selectedThemeTitle: String {
        availableThemes.first(where: { $0.selection == selectedTheme })?.displayName
            ?? session.hotThemeStore.descriptor(for: selectedTheme).displayName
    }

    func requestRender(elapsedSec: TimeInterval, force: Bool = false) {
        let key = RenderKey(
            elapsedBucket: Int64((elapsedSec * 50.0).rounded()),
            selection: selectedTheme,
            showPowerWaveform: showPowerWaveform,
            lightAppearanceOverride: lightAppearanceOverride
        )
        let req = RenderRequest(
            elapsedSec: elapsedSec,
            selection: selectedTheme,
            showPowerWaveform: showPowerWaveform,
            lightAppearanceOverride: lightAppearanceOverride,
            key: key
        )

        var shouldStart = false
        stateLock.lock()
        if !force, key == lastCompletedKey, pendingRequest == nil {
            stateLock.unlock()
            return
        }
        pendingRequest = req
        if !isRendering {
            isRendering = true
            shouldStart = true
        }
        stateLock.unlock()

        if shouldStart {
            drainNextRender()
        }
    }

    private func drainNextRender() {
        renderQueue.async { [weak self] in
            guard let self else { return }
            while true {
                self.stateLock.lock()
                guard let req = self.pendingRequest else {
                    self.isRendering = false
                    self.stateLock.unlock()
                    return
                }
                self.pendingRequest = nil
                self.stateLock.unlock()

                let output = self.session.renderFrame(
                    atElapsed: req.elapsedSec,
                    selection: req.selection,
                    screenProfile: .fiveInch,
                    showPowerWaveform: req.showPowerWaveform,
                    lightAppearanceOverride: req.lightAppearanceOverride
                )

                self.stateLock.lock()
                self.lastCompletedKey = req.key
                self.stateLock.unlock()

                if let image = output?.image {
                    Task { @MainActor [weak self] in
                        self?.renderedImage = image
                    }
                }
            }
        }
    }

    func releaseResources() {
        stateLock.lock()
        pendingRequest = nil
        lastCompletedKey = nil
        stateLock.unlock()
        renderedImage = nil
        renderQueue.async { [session] in
            session.releaseResources()
        }
    }
}

/// Phase 6+: Strictly offline trip playback view (Map / Real Dashboard Theme / Combined).
/// Never connects BLE, never sends vehicle commands, never writes live telemetry or mutates global state.
struct TripPlaybackView: View {
    let trip: RecordedTrip
    let timelineEvents: [RideTimelineEvent]
    var onRequestSplitAtTimestamp: ((TimeInterval) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var replayVM: TripDashboardReplayViewModel
    private let routeSegments: [[CLLocationCoordinate2D]]
    private let manualMarkers: [TripManualMarker]
    private let speedRates: [Double] = [0.5, 1.0, 2.0, 4.0, 8.0]

    @State private var displayMode: TripPlaybackDisplayMode = .combined
    @State private var elapsedSec: TimeInterval = 0
    @State private var isPlaying: Bool = false
    @State private var playbackRate: Double = 1.0
    @State private var showThemePickerSheet: Bool = false
    private let timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    init(
        trip: RecordedTrip,
        timelineEvents: [RideTimelineEvent] = [],
        initialThemeSelection: ThemeSelection? = nil,
        onRequestSplitAtTimestamp: ((TimeInterval) -> Void)? = nil
    ) {
        self.trip = trip
        self.timelineEvents = timelineEvents
        self.onRequestSplitAtTimestamp = onRequestSplitAtTimestamp
        self.manualMarkers = TripManualMarkerStore.shared.markers(forTripId: trip.id)
        let vm = TripDashboardReplayViewModel(trip: trip, initialSelection: initialThemeSelection)
        _replayVM = StateObject(wrappedValue: vm)
        self.routeSegments = vm.session.playbackEngine.routeCoordinateSegments.map { seg in
            seg.map { pt in
                let d = TripGeoMath.toDisplayCoordinate(latitude: pt.latitude, longitude: pt.longitude)
                return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
            }
        }
    }

    private var engine: RidePlaybackEngine { replayVM.session.playbackEngine }

    private var currentFrame: RidePlaybackFrame {
        engine.frame(atElapsed: elapsedSec)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let isLandscape = geo.size.width > geo.size.height
                VStack(spacing: isLandscape ? 8 : 10) {
                    modeAndThemeToolbar

                    contentStage(isLandscape: isLandscape, containerSize: geo.size)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if !timelineEvents.isEmpty && !isLandscape {
                        eventQuickJumpBar
                    }

                    transportControlsCard(compact: isLandscape)
                }
                .padding(isLandscape ? 10 : 14)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("离线行程回放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("离线隔离 · 无车辆连接")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if let onRequestSplitAtTimestamp, engine.pointCount >= 2 {
                            Button {
                                isPlaying = false
                                let ts = currentFrame.timestamp
                                dismiss()
                                onRequestSplitAtTimestamp(ts)
                            } label: {
                                Label("此处拆分", systemImage: "scissors")
                                    .font(.caption.weight(.medium))
                            }
                        }
                        Button("完成") {
                            isPlaying = false
                            replayVM.releaseResources()
                            dismiss()
                        }
                    }
                }
            }
            .sheet(isPresented: $showThemePickerSheet) {
                ReplayThemePickerSheet(
                    themes: replayVM.availableThemes,
                    selected: replayVM.selectedTheme,
                    onSelect: { selection in
                        replayVM.selectedTheme = selection
                        showThemePickerSheet = false
                        triggerDashboardRenderIfNeeded(force: true)
                    }
                )
            }
            .onAppear {
                triggerDashboardRenderIfNeeded(force: true)
            }
            .onDisappear {
                isPlaying = false
                replayVM.releaseResources()
            }
            .onChange(of: scenePhase) { phase in
                if phase != .active {
                    isPlaying = false
                    replayVM.releaseResources()
                } else {
                    triggerDashboardRenderIfNeeded(force: true)
                }
            }
            .onChange(of: elapsedSec) { _ in
                triggerDashboardRenderIfNeeded()
            }
            .onChange(of: displayMode) { _ in
                triggerDashboardRenderIfNeeded(force: true)
            }
            .onChange(of: replayVM.showPowerWaveform) { _ in
                triggerDashboardRenderIfNeeded(force: true)
            }
            .onChange(of: replayVM.lightAppearanceOverride) { _ in
                triggerDashboardRenderIfNeeded(force: true)
            }
            .onReceive(timer) { _ in
                guard isPlaying else { return }
                let next = elapsedSec + 0.05 * playbackRate
                if next >= engine.totalDurationSec {
                    elapsedSec = engine.totalDurationSec
                    isPlaying = false
                } else {
                    elapsedSec = next
                }
            }
        }
    }

    private func triggerDashboardRenderIfNeeded(force: Bool = false) {
        guard displayMode != .map else { return }
        replayVM.requestRender(elapsedSec: elapsedSec, force: force)
    }

    private var modeAndThemeToolbar: some View {
        HStack(spacing: 8) {
            Picker("回放模式", selection: $displayMode) {
                ForEach(TripPlaybackDisplayMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 190)

            Spacer(minLength: 4)

            if displayMode != .map {
                Button {
                    showThemePickerSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.caption)
                        Text(replayVM.selectedThemeTitle)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    replayVM.showPowerWaveform.toggle()
                } label: {
                    Image(systemName: replayVM.showPowerWaveform ? "waveform.path.ecg" : "waveform.path")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(replayVM.showPowerWaveform ? Color.accentColor : Color.secondary)
                        .padding(7)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("功率波形浮窗")

                Button {
                    if replayVM.lightAppearanceOverride == true {
                        replayVM.lightAppearanceOverride = false
                    } else if replayVM.lightAppearanceOverride == false {
                        replayVM.lightAppearanceOverride = nil
                    } else {
                        replayVM.lightAppearanceOverride = true
                    }
                } label: {
                    let icon: String = {
                        switch replayVM.lightAppearanceOverride {
                        case true: return "sun.max.fill"
                        case false: return "moon.fill"
                        case nil: return "circle.lefthalf.filled"
                        }
                    }()
                    Image(systemName: icon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(replayVM.lightAppearanceOverride == true ? Color.orange : Color.primary)
                        .padding(7)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换回放日夜外观")
            }
        }
    }

    @ViewBuilder
    private func contentStage(isLandscape: Bool, containerSize: CGSize) -> some View {
        let frame = currentFrame
        switch displayMode {
        case .map:
            VStack(spacing: 10) {
                numericTelemetryStrip(frame: frame)
                mapPanel(frame: frame)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .dashboard:
            VStack(spacing: 8) {
                realDashboardCanvasCard(frame: frame)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                numericTelemetryStrip(frame: frame)
            }
        case .combined:
            if isLandscape {
                HStack(spacing: 10) {
                    VStack(spacing: 6) {
                        realDashboardCanvasCard(frame: frame)
                        numericTelemetryStrip(frame: frame)
                    }
                    .frame(width: max(260, containerSize.width * 0.56))

                    mapPanel(frame: frame)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 10) {
                    realDashboardCanvasCard(frame: frame)
                        .aspectRatio(848.0 / 480.0, contentMode: .fit)
                    numericTelemetryStrip(frame: frame)
                    mapPanel(frame: frame)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func realDashboardCanvasCard(frame: RidePlaybackFrame) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black)

            if let cg = replayVM.renderedImage {
                Image(decorative: cg, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(848.0 / 480.0, contentMode: .fit)
            } else {
                ProgressView("正在渲染仪表主题…")
                    .tint(.white)
                    .foregroundStyle(.white.opacity(0.85))
            }

            if frame.isTelemetryGap {
                VStack {
                    HStack {
                        let badgeText: String = {
                            if frame.isSegmentBreak {
                                let gapStr = frame.gapDurationSec.map { "间隔 \(TripHistoryView.formatDuration($0))" } ?? "跨段边界"
                                return "行程分段断点（\(gapStr)）· 无跨段插值"
                            }
                            let gapStr = frame.gapDurationSec.map { "断连 \(Int($0.rounded()))s" } ?? "无采样"
                            return "遥测缺失（\(gapStr)）· 不伪造数据"
                        }()
                        Text(badgeText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.88), in: Capsule())
                        Spacer()
                    }
                    Spacer()
                }
                .padding(10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func mapPanel(frame: RidePlaybackFrame) -> some View {
        if !routeSegments.isEmpty {
            let pinCoord: CLLocationCoordinate2D? = {
                if frame.hasValidCoordinate {
                    let d = TripGeoMath.toDisplayCoordinate(latitude: frame.latitude, longitude: frame.longitude)
                    return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
                }
                if let lat = frame.lastKnownLatitude, let lon = frame.lastKnownLongitude {
                    let d = TripGeoMath.toDisplayCoordinate(latitude: lat, longitude: lon)
                    return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
                }
                return nil
            }()
            PlaybackMapView(
                routeSegments: routeSegments,
                cursorCoord: pinCoord,
                isTelemetryGap: frame.isTelemetryGap
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            VStack(spacing: 6) {
                Image(systemName: "location.slash")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text("当前行程无有效 GPS 轨迹（仅遥测回放）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func numericTelemetryStrip(frame: RidePlaybackFrame) -> some View {
        let snap = engine.makeTelemetrySnapshot(for: frame)
        return HStack(spacing: 10) {
            metricPill(
                title: "车速",
                value: frame.isTelemetryGap ? "--" : String(format: "%.1f km/h", snap.speedKmh),
                tint: frame.isTelemetryGap ? .orange : .primary
            )
            metricPill(
                title: "功率",
                value: frame.isTelemetryGap ? "-- W" : TelemetrySnapshot.formatPower(frame.powerWatts),
                tint: frame.isTelemetryGap ? .secondary : ((frame.powerWatts ?? 0) < 0 ? .green : .orange)
            )
            metricPill(
                title: "电流",
                value: (!frame.isTelemetryGap && frame.currentA != nil) ? String(format: "%.1f A", frame.currentA!) : "--",
                tint: .primary
            )
            metricPill(
                title: "电压",
                value: (!frame.isTelemetryGap && frame.voltageV != nil) ? String(format: "%.1f V", frame.voltageV!) : "--",
                tint: .primary
            )
            metricPill(
                title: "SOC",
                value: (!frame.isTelemetryGap && frame.socPercent != nil) ? "\(frame.socPercent!)%" : "--",
                tint: .blue
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func metricPill(title: String, value: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }

    private var eventQuickJumpBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(timelineEvents) { ev in
                    Button {
                        elapsedSec = min(engine.totalDurationSec, max(0, ev.elapsedSec))
                    } label: {
                        Text("\(ev.title) · \(TripHistoryView.formatDuration(ev.elapsedSec))")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func transportControlsCard(compact: Bool) -> some View {
        VStack(spacing: compact ? 4 : 8) {
            if !manualMarkers.isEmpty {
                TripPlaybackManualMarkerStrip(
                    markers: manualMarkers,
                    tripStartTimestamp: trip.trackPoints.first?.timestamp ?? trip.summary.startedAt,
                    totalDurationSec: engine.totalDurationSec
                ) { targetElapsed in
                    elapsedSec = min(engine.totalDurationSec, max(0, targetElapsed))
                }
            }

            Slider(value: $elapsedSec, in: 0...max(1.0, engine.totalDurationSec))
                .tint(.blue)

            HStack {
                Text(TripHistoryView.formatDuration(elapsedSec))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.2f / %.2f km", currentFrame.distanceKm, trip.summary.distanceKm))
                    .font(.caption.weight(.semibold).monospacedDigit())
                Spacer()
                Text(TripHistoryView.formatDuration(engine.totalDurationSec))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                Button {
                    elapsedSec = max(0, elapsedSec - 10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(compact ? .body : .title3)
                }

                Button {
                    if elapsedSec >= engine.totalDurationSec - 0.1 { elapsedSec = 0 }
                    isPlaying.toggle()
                } label: {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: compact ? 32 : 40))
                }

                Button {
                    elapsedSec = min(engine.totalDurationSec, elapsedSec + 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(compact ? .body : .title3)
                }

                Spacer()

                Picker("倍速", selection: $playbackRate) {
                    ForEach(speedRates, id: \.self) { r in
                        Text(r == floor(r) ? "\(Int(r))x" : String(format: "%.1fx", r)).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 210)
            }
        }
        .padding(compact ? 8 : 12)
        .customNativeCard()
    }
}

private struct ReplayThemePickerSheet: View {
    let themes: [AnyThemeDescriptor]
    let selected: ThemeSelection
    let onSelect: (ThemeSelection) -> Void
    @Environment(\.dismiss) private var dismiss

    private var hotThemes: [AnyThemeDescriptor] {
        themes.filter { $0.isHotLoaded }
    }

    private var builtinThemes: [AnyThemeDescriptor] {
        themes.filter { !$0.isHotLoaded }
    }

    var body: some View {
        NavigationStack {
            List {
                if !hotThemes.isEmpty {
                    Section("FluxVM / 定制主题") {
                        ForEach(hotThemes, id: \.id) { desc in
                            themeRow(desc)
                        }
                    }
                }
                Section("内置主题") {
                    ForEach(builtinThemes, id: \.id) { desc in
                        themeRow(desc)
                    }
                }
            }
            .navigationTitle("选择回放仪表主题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func themeRow(_ desc: AnyThemeDescriptor) -> some View {
        Button {
            onSelect(desc.selection)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(desc.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(desc.isHotLoaded ? "FluxVM · \(desc.shortId)" : "内置 · \(desc.shortId)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if desc.selection == selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

private struct PlaybackMapView: UIViewRepresentable {
    let routeSegments: [[CLLocationCoordinate2D]]
    let cursorCoord: CLLocationCoordinate2D?
    let isTelemetryGap: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        var unionRect = MKMapRect.null
        for seg in routeSegments where seg.count >= 2 {
            let poly = MKPolyline(coordinates: seg, count: seg.count)
            map.addOverlay(poly)
            unionRect = unionRect.isNull ? poly.boundingMapRect : unionRect.union(poly.boundingMapRect)
        }
        if !unionRect.isNull && !unionRect.isEmpty {
            map.setVisibleMapRect(unionRect, edgePadding: UIEdgeInsets(top: 28, left: 28, bottom: 28, right: 28), animated: false)
        }
        return map
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        if let cursorCoord {
            let title = isTelemetryGap ? "断连前最后已知位置" : "当前位置"
            if let existing = context.coordinator.cursorAnnotation {
                existing.coordinate = cursorCoord
                existing.title = title
            } else {
                let pin = MKPointAnnotation()
                pin.coordinate = cursorCoord
                pin.title = title
                context.coordinator.cursorAnnotation = pin
                mapView.addAnnotation(pin)
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var cursorAnnotation: MKPointAnnotation?

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: poly)
                r.strokeColor = .systemBlue
                r.lineWidth = 4.5
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
#endif
