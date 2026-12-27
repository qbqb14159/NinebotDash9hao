// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import CoreLocation
import MapKit
#if canImport(NinebotDashCore)
import NinebotDashCore
#endif
import SwiftUI
import UIKit

/// 停车位置自动记录与寻车界面（仅展示已记录的停车点，不启动持续后台定位，不上传位置）。
struct ParkingLocationView: View {
    @ObservedObject var customStore: CustomFeatureStore
    @ObservedObject private var extStore = RideV3ExtensionStore.shared
    @Environment(\.openURL) private var openURL

    @State private var records: [ParkingLocationRecord] = []
    @State private var selectedVehicleKey: String = ParkingLocationStore.defaultVehicleKey
    @State private var autoRecordEnabled: Bool = true
    @State private var storageState: ParkingLocationStorageState = .healthy
    @State private var nowTimestamp: TimeInterval = Date().timeIntervalSince1970

    @State private var showManualEditor = false
    @State private var confirmClear = false
    @State private var alertMessage: String?

    private let clockTimer = Timer.publish(every: 30.0, on: .main, in: .common).autoconnect()

    private var activeRecord: ParkingLocationRecord? {
        records.first { $0.vehicleKey == selectedVehicleKey }
    }

    private var availableVehicleKeys: [String] {
        var keys = records.map(\.vehicleKey)
        if !keys.contains(ParkingLocationStore.defaultVehicleKey) {
            keys.insert(ParkingLocationStore.defaultVehicleKey, at: 0)
        }
        return keys
    }

    /// 仅被动读取已有的最新一次骑行/GPS 坐标（不触发新的定位权限或后台定位）。
    private var passiveCurrentWGS84: NavigationGeoPoint? {
        if let pt = CustomRideSessionHub.shared.currentLiveCoordinate() {
            return NavigationGeoPoint(latitude: pt.latitude, longitude: pt.longitude)
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !storageState.isHealthy {
                    storageWarningCard
                }

                vehicleSelectorAndToggleCard

                if let record = activeRecord {
                    parkingMapCard(record)
                    parkingDetailsCard(record)
                    navigationActionsCard(record)
                } else {
                    emptyParkingCard
                }

                managementActionsCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("停车位置与寻车")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reloadState()
        }
        .onChange(of: customStore.parkingLocationRevision) { _ in
            reloadState()
        }
        .onReceive(clockTimer) { _ in
            nowTimestamp = Date().timeIntervalSince1970
        }
        .sheet(isPresented: $showManualEditor) {
            ParkingLocationManualEditorSheet(
                vehicleKey: selectedVehicleKey,
                existingRecord: activeRecord,
                fallbackCenterGCJ02: passiveCurrentWGS84.map { GeoCoordMath.wgs84ToGcj02($0) }
            ) {
                customStore.bumpParkingLocationRevision()
                reloadState()
            }
        }
        .confirmationDialog(
            "清除当前车辆的停车位置？",
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button("清除停车位置", role: .destructive) {
                clearActiveParkingLocation()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅移除当前车辆（\(vehicleDisplayName(selectedVehicleKey))）已保存的停车坐标，不影响历史骑行记录。")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - Cards

    private var storageWarningCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text("停车位置存储异常（只读保护）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                Text(storageWarningDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.red.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.red.opacity(0.35), lineWidth: 1)
        )
    }

    private var vehicleSelectorAndToggleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("车辆档案", systemImage: "bicycle")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if availableVehicleKeys.count > 1 {
                    Picker("车辆档案", selection: $selectedVehicleKey) {
                        ForEach(availableVehicleKeys, id: \.self) { key in
                            Text(vehicleDisplayName(key)).tag(key)
                        }
                    }
                    .pickerStyle(.menu)
                } else {
                    Text(vehicleDisplayName(selectedVehicleKey))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Toggle(isOn: Binding(
                get: { autoRecordEnabled },
                set: { newValue in
                    updateAutoRecordSetting(newValue)
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动记录停车位置")
                        .font(.subheadline)
                    Text("仅在行程归档或下电确认时保存最后有效停车点，不开启持续后台定位。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!storageState.isHealthy)
        }
        .padding(14)
        .customNativeCard()
    }

    private func parkingMapCard(_ record: ParkingLocationRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if record.isUncertainAccuracy {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text("定位精度不足（±\(Int(record.horizontalAccuracyMeters.rounded()))m），仅供参考，非车辆实时位置")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            ParkingMapSnapshotRepresentable(
                coordinateGCJ02: CLLocationCoordinate2D(
                    latitude: record.displayCoordinateGCJ02.latitude,
                    longitude: record.displayCoordinateGCJ02.longitude
                ),
                uncertaintyRadiusMeters: record.isUncertainAccuracy ? max(20.0, record.horizontalAccuracyMeters) : nil,
                annotationTitle: vehicleDisplayName(record.vehicleKey)
            )
            .frame(height: 230)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(14)
        .customNativeCard()
    }

    private func parkingDetailsCard(_ record: ParkingLocationRecord) -> some View {
        let elapsedSec = max(0.0, nowTimestamp - record.parkedAt)
        let metrics = passiveCurrentWGS84.map { record.finderMetrics(from: $0, now: nowTimestamp) }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("停车详情", systemImage: "mappin.and.ellipse")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(sourceBadgeText(record.source))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                metricCell(title: "停车时间", value: formattedDate(record.parkedAt))
                metricCell(title: "已停时长", value: formattedDuration(elapsedSec))
                metricCell(
                    title: "定位精度",
                    value: String(format: "±%.0f m", record.horizontalAccuracyMeters),
                    tint: record.isUncertainAccuracy ? .orange : .primary
                )
                if let m = metrics {
                    metricCell(
                        title: "距上次定位",
                        value: "\(formattedDistance(m.distanceMeters)) · \(compassDirection(m.bearingDegrees))"
                    )
                } else {
                    metricCell(title: "相对方位", value: "需现场导航查看")
                }
            }

            if let note = record.note, !note.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "note.text")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }

            Text("注：停车位置仅保存在本机，不会上传云端；显示位置为停车瞬间记录，非车辆实时位置。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .customNativeCard()
    }

    private func navigationActionsCard(_ record: ParkingLocationRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("一键步行寻车")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 10) {
                Button {
                    if let url = record.appleMapsWalkingURL(label: vehicleDisplayName(record.vehicleKey)) {
                        openURL(url)
                    }
                } label: {
                    Label("Apple 地图", systemImage: "map.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    guard let url = record.amapWalkingURL(label: vehicleDisplayName(record.vehicleKey)) else { return }
                    if UIApplication.shared.canOpenURL(url) {
                        openURL(url)
                    } else {
                        alertMessage = "未检测到高德地图 App，请改用 Apple 地图步行导航。"
                    }
                } label: {
                    Label("高德地图", systemImage: "location.north.line.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    private var emptyParkingCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "parkingsign.circle")
                .font(.system(size: 38))
                .foregroundStyle(.secondary)
            Text("暂无停车位置记录")
                .font(.subheadline.weight(.semibold))
            Text("完成一次带有效定位的骑行归档或车辆下电后会自动记录；您也可以手动在地图上标注停车点。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .customNativeCard()
    }

    private var managementActionsCard: some View {
        HStack(spacing: 10) {
            Button {
                showManualEditor = true
            } label: {
                Label(activeRecord == nil ? "手动标注停车点" : "手动修正位置", systemImage: "mappin.and.ellipse.circle")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!storageState.isHealthy)

            if activeRecord != nil {
                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Label("清除位置", systemImage: "trash")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .disabled(!storageState.isHealthy)
            }
        }
        .padding(14)
        .customNativeCard()
    }

    // MARK: - Helpers

    private func metricCell(title: String, value: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func reloadState() {
        let store = ParkingLocationStore.shared
        storageState = store.storageState
        autoRecordEnabled = store.settings.autoRecordEnabled
        records = store.allParkingLocations()
        if !availableVehicleKeys.contains(selectedVehicleKey), let first = availableVehicleKeys.first {
            selectedVehicleKey = first
        }
        nowTimestamp = Date().timeIntervalSince1970
    }

    private func updateAutoRecordSetting(_ enabled: Bool) {
        let store = ParkingLocationStore.shared
        var next = store.settings
        next.autoRecordEnabled = enabled
        switch store.updateSettings(next) {
        case .success(let saved):
            autoRecordEnabled = saved.autoRecordEnabled
        case .failure(let err):
            autoRecordEnabled = store.settings.autoRecordEnabled
            alertMessage = err.localizedDescription
        }
    }

    private func clearActiveParkingLocation() {
        switch ParkingLocationStore.shared.clearParkingLocation(vehicleKey: selectedVehicleKey) {
        case .success:
            customStore.bumpParkingLocationRevision()
            reloadState()
        case .failure(let err):
            alertMessage = err.localizedDescription
        }
    }

    private var storageWarningDetail: String {
        switch storageState {
        case .healthy:
            return ""
        case .readFailed(let detail):
            return "读取停车位置文件失败（\(detail)）。已进入只读保护模式，未覆盖原件。"
        case .corrupted(let detail):
            return "停车位置文件格式损坏（\(detail)）。已进入只读保护模式，未覆盖原件。"
        }
    }

    private func vehicleDisplayName(_ key: String) -> String {
        extStore.vehicleDisplayName(forVehicleKey: key)
    }

    private func sourceBadgeText(_ source: ParkingLocationSource) -> String {
        switch source {
        case .rideArchiveConfirmed: return "归档自动记录"
        case .powerOffConfirmed: return "下电自动记录"
        case .manualOverride: return "手动修正"
        }
    }

    private func formattedDate(_ ts: TimeInterval) -> String {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: ts))
    }

    private func formattedDuration(_ sec: TimeInterval) -> String {
        let totalMin = Int(max(0.0, sec) / 60.0)
        if totalMin < 60 { return "\(totalMin) 分钟" }
        let hours = totalMin / 60
        let mins = totalMin % 60
        if hours < 24 { return "\(hours) 小时 \(mins) 分" }
        let days = hours / 24
        return "\(days) 天 \(hours % 24) 小时"
    }

    private func formattedDistance(_ meters: Double) -> String {
        if meters >= 1000.0 {
            return String(format: "%.2f km", meters / 1000.0)
        }
        return String(format: "%.0f m", meters)
    }

    private func compassDirection(_ bearingDeg: Double) -> String {
        let normalized = (bearingDeg.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let dirs = ["正北", "东北", "正东", "东南", "正南", "西南", "正西", "西北"]
        let idx = Int(((normalized + 22.5) / 45.0).rounded(.down)) % 8
        return dirs[idx]
    }
}

// MARK: - MapKit Preview Representable

private struct ParkingMapSnapshotRepresentable: UIViewRepresentable {
    let coordinateGCJ02: CLLocationCoordinate2D
    let uncertaintyRadiusMeters: Double?
    let annotationTitle: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        map.showsCompass = true
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.removeAnnotations(map.annotations)
        map.removeOverlays(map.overlays)

        let ann = MKPointAnnotation()
        ann.coordinate = coordinateGCJ02
        ann.title = annotationTitle
        map.addAnnotation(ann)

        let spanMeters = max(250.0, (uncertaintyRadiusMeters ?? 80.0) * 4.0)
        let region = MKCoordinateRegion(
            center: coordinateGCJ02,
            latitudinalMeters: spanMeters,
            longitudinalMeters: spanMeters
        )
        map.setRegion(region, animated: false)

        if let radius = uncertaintyRadiusMeters, radius > 0 {
            let circle = MKCircle(center: coordinateGCJ02, radius: radius)
            map.addOverlay(circle)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let circle = overlay as? MKCircle {
                let r = MKCircleRenderer(circle: circle)
                r.fillColor = UIColor.systemOrange.withAlphaComponent(0.18)
                r.strokeColor = UIColor.systemOrange.withAlphaComponent(0.85)
                r.lineWidth = 1.5
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

// MARK: - Manual Coordinate Picker Sheet

private struct ParkingLocationManualEditorSheet: View {
    let vehicleKey: String
    let existingRecord: ParkingLocationRecord?
    let fallbackCenterGCJ02: NavigationGeoPoint?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var pickedGCJ02: CLLocationCoordinate2D
    @State private var noteText: String
    @State private var errorMessage: String?

    init(
        vehicleKey: String,
        existingRecord: ParkingLocationRecord?,
        fallbackCenterGCJ02: NavigationGeoPoint?,
        onSaved: @escaping () -> Void
    ) {
        self.vehicleKey = vehicleKey
        self.existingRecord = existingRecord
        self.fallbackCenterGCJ02 = fallbackCenterGCJ02
        self.onSaved = onSaved

        let initialCenter: CLLocationCoordinate2D
        if let rec = existingRecord {
            initialCenter = CLLocationCoordinate2D(
                latitude: rec.displayCoordinateGCJ02.latitude,
                longitude: rec.displayCoordinateGCJ02.longitude
            )
        } else if let fb = fallbackCenterGCJ02 {
            initialCenter = CLLocationCoordinate2D(latitude: fb.latitude, longitude: fb.longitude)
        } else {
            initialCenter = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        }
        _pickedGCJ02 = State(initialValue: initialCenter)
        _noteText = State(initialValue: existingRecord?.note ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("拖动或轻点地图选择停车位置（保存时将自动转换为 WGS-84 基准坐标）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                InteractivePointPickerMapView(coordinateGCJ02: $pickedGCJ02, circleRadiusMeters: nil)
                    .frame(maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 8) {
                    Text(String(format: "已选地图坐标 (GCJ-02): %.5f, %.5f", pickedGCJ02.latitude, pickedGCJ02.longitude))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    TextField("停车备注（可选，如 B2 层 C 区 08 号）", text: $noteText)
                        .textFieldStyle(.roundedBorder)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .navigationTitle("手动修正停车位置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveManualPoint()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func saveManualPoint() {
        let trimmedNote = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = ParkingLocationStore.shared.setManualParkingLocationFromGCJ02(
            vehicleKey: vehicleKey,
            latitudeGCJ02: pickedGCJ02.latitude,
            longitudeGCJ02: pickedGCJ02.longitude,
            note: trimmedNote.isEmpty ? nil : trimmedNote
        )
        switch result {
        case .success:
            onSaved()
            dismiss()
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}

/// 可点击选点的 MapKit 视图（供停车手动修正与隐私区域圆心编辑复用）。
struct InteractivePointPickerMapView: UIViewRepresentable {
    @Binding var coordinateGCJ02: CLLocationCoordinate2D
    var circleRadiusMeters: Double?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isRotateEnabled = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        map.addGestureRecognizer(tap)

        let span = max(400.0, (circleRadiusMeters ?? 150.0) * 3.2)
        map.setRegion(
            MKCoordinateRegion(center: coordinateGCJ02, latitudinalMeters: span, longitudinalMeters: span),
            animated: false
        )
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        map.removeAnnotations(map.annotations)
        map.removeOverlays(map.overlays)

        let ann = MKPointAnnotation()
        ann.coordinate = coordinateGCJ02
        map.addAnnotation(ann)

        if let r = circleRadiusMeters, r > 0 {
            map.addOverlay(MKCircle(center: coordinateGCJ02, radius: r))
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: InteractivePointPickerMapView

        init(parent: InteractivePointPickerMapView) {
            self.parent = parent
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let map = gesture.view as? MKMapView else { return }
            let pt = gesture.location(in: map)
            let coord = map.convert(pt, toCoordinateFrom: map)
            guard CLLocationCoordinate2DIsValid(coord) else { return }
            parent.coordinateGCJ02 = coord
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let circle = overlay as? MKCircle {
                let r = MKCircleRenderer(circle: circle)
                r.fillColor = UIColor.systemIndigo.withAlphaComponent(0.18)
                r.strokeColor = UIColor.systemIndigo.withAlphaComponent(0.85)
                r.lineWidth = 1.5
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
#endif
