// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import Combine
import MapKit
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Phase 6: Strictly offline trip playback view (Map + Progress + In-App Dashboard Gauge).
/// Never connects BLE, never sends vehicle commands, never writes new trips.
struct TripPlaybackView: View {
    let trip: RecordedTrip
    let timelineEvents: [RideTimelineEvent]
    @Environment(\.dismiss) private var dismiss

    private let engine: RidePlaybackEngine
    private let routeSegments: [[CLLocationCoordinate2D]]
    private let speedRates: [Double] = [0.5, 1.0, 2.0, 4.0, 8.0]

    @State private var elapsedSec: TimeInterval = 0
    @State private var isPlaying: Bool = false
    @State private var playbackRate: Double = 2.0
    @State private var selectedThemeName: String = "经典双表盘（离线回放）"
    private let timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    init(trip: RecordedTrip, timelineEvents: [RideTimelineEvent] = []) {
        self.trip = trip
        self.timelineEvents = timelineEvents
        let eng = RidePlaybackEngine(trip: trip)
        self.engine = eng
        self.routeSegments = eng.routeCoordinateSegments.map { seg in
            seg.map { pt in
                let d = TripGeoMath.toDisplayCoordinate(latitude: pt.latitude, longitude: pt.longitude)
                return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
            }
        }
    }

    private var currentFrame: RidePlaybackFrame {
        engine.frame(atElapsed: elapsedSec)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                // 1. Synchronized Offline Dashboard Gauge Preview
                offlineDashboardPanel(frame: currentFrame)

                // 2. Synchronized Map View with Segmented Polylines (Never Bridged Across Gaps)
                if !routeSegments.isEmpty {
                    let pinCoord: CLLocationCoordinate2D? = {
                        if currentFrame.hasValidCoordinate {
                            let d = TripGeoMath.toDisplayCoordinate(latitude: currentFrame.latitude, longitude: currentFrame.longitude)
                            return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
                        }
                        if let lat = currentFrame.lastKnownLatitude, let lon = currentFrame.lastKnownLongitude {
                            let d = TripGeoMath.toDisplayCoordinate(latitude: lat, longitude: lon)
                            return CLLocationCoordinate2D(latitude: d.latitude, longitude: d.longitude)
                        }
                        return nil
                    }()
                    PlaybackMapView(
                        routeSegments: routeSegments,
                        cursorCoord: pinCoord,
                        isTelemetryGap: currentFrame.isTelemetryGap
                    )
                    .frame(maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                // 3. Event Quick-Jump Bar
                if !timelineEvents.isEmpty {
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

                // 4. Scrubber & Transport Controls
                VStack(spacing: 8) {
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
                                .font(.title3)
                        }

                        Button {
                            if elapsedSec >= engine.totalDurationSec - 0.1 { elapsedSec = 0 }
                            isPlaying.toggle()
                        } label: {
                            Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 42))
                        }

                        Button {
                            elapsedSec = min(engine.totalDurationSec, elapsedSec + 10)
                        } label: {
                            Image(systemName: "goforward.10")
                                .font(.title3)
                        }

                        Spacer()

                        Picker("倍速", selection: $playbackRate) {
                            ForEach(speedRates, id: \.self) { r in
                                Text(r == floor(r) ? "\(Int(r))x" : String(format: "%.1fx", r)).tag(r)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 200)
                    }
                }
                .padding(12)
                .customNativeCard()
            }
            .padding(14)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("离线行程回放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("仅 App 内回放 · 无车辆连接")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        isPlaying = false
                        dismiss()
                    }
                }
            }
            .onReceive(timer) { _ in
                guard isPlaying else { return }
                let next = elapsedSec + 0.1 * playbackRate
                if next >= engine.totalDurationSec {
                    elapsedSec = engine.totalDurationSec
                    isPlaying = false
                } else {
                    elapsedSec = next
                }
            }
        }
    }

    private func offlineDashboardPanel(frame: RidePlaybackFrame) -> some View {
        let snap = engine.makeTelemetrySnapshot(for: frame)
        return VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(frame.isTelemetryGap ? "--" : String(format: "%.1f", snap.speedKmh))
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(frame.isTelemetryGap ? .orange : .white)
                    if frame.isTelemetryGap {
                        let gapStr = frame.gapDurationSec.map { "断连 \(Int($0.rounded()))s" } ?? "无采样"
                        Text("遥测缺失（\(gapStr)）· 地图保留最后已知位置")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else {
                        Text("km/h · \(snap.vehicleGear.hasData ? snap.vehicleGear.label + "档" : "回放")")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text(frame.isTelemetryGap ? "-- W" : TelemetrySnapshot.formatPower(snap.vehiclePowerWatts))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(
                            frame.isTelemetryGap
                                ? Color.secondary
                                : ((snap.vehiclePowerWatts ?? 0) < 0 ? Color.green : Color.orange)
                        )
                    HStack(spacing: 10) {
                        if !frame.isTelemetryGap {
                            if let v = frame.voltageV {
                                Text(String(format: "%.1fV", v))
                            }
                            if let c = frame.currentA {
                                Text(String(format: "%.1fA", c))
                            }
                            if let soc = frame.socPercent {
                                Text("\(soc)%")
                            }
                            if let d = frame.cellDeltaMv {
                                Text("Δ\(d)mV")
                            }
                        } else {
                            Text("等待恢复采样")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(14)
            .background(
                LinearGradient(colors: [Color(red: 0.08, green: 0.11, blue: 0.18), Color(red: 0.12, green: 0.16, blue: 0.25)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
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
