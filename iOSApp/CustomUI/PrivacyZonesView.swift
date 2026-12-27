// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import CoreLocation
import MapKit
#if canImport(NinebotDashCore)
import NinebotDashCore
#endif
import SwiftUI

/// 自定义圆形隐私区域管理页面（与「起终点 300m 脱敏」叠加生效，统一作用于海报、周/月/年报与 GPX/CSV 分享导出）。
struct PrivacyZonesView: View {
    @ObservedObject var customStore: CustomFeatureStore

    @State private var zones: [PrivacyZone] = []
    @State private var storageState: PrivacyZoneStorageState = .healthy
    @State private var editorTarget: PrivacyZoneEditorTarget?
    @State private var zonePendingDelete: PrivacyZone?
    @State private var errorMessage: String?

    private enum PrivacyZoneEditorTarget: Identifiable {
        case create
        case edit(PrivacyZone)

        var id: String {
            switch self {
            case .create: return "create"
            case .edit(let z): return z.id
            }
        }
    }

    var body: some View {
        List {
            if !storageState.isHealthy {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("隐私区域存储异常（fail-closed 保护）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.red)
                            Text(storageWarningDetail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("叠加脱敏生效规则", systemImage: "shield.lefthalf.filled")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.indigo)
                    Text("• 已启用的自定义隐私区域可互相重叠，并与「隐藏起终点 300m」叠加生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("• 统一作用于：单次骑行分享海报、周/月/年报足迹、以及 GPX / CSV 对外分享导出。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("• 完整数据备份（.ndtrips.json）保留原始轨迹用于迁移恢复，不受隐私区域裁剪。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section {
                if zones.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "mappin.slash.circle")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("尚未添加自定义隐私区域")
                            .font(.subheadline.weight(.medium))
                        Text("可添加家、公司或常去地点（半径 50m–5000m），对外分享时自动断开并隐藏落入区域内的轨迹段。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                } else {
                    ForEach(zones) { zone in
                        zoneRow(zone)
                    }
                }
            } header: {
                HStack {
                    Text("已配置区域（\(zones.filter(\.isEnabled).count)/\(zones.count) 启用）")
                    Spacer()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("隐私区域管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorTarget = .create
                } label: {
                    Label("新增区域", systemImage: "plus")
                }
                .disabled(!storageState.isHealthy)
            }
        }
        .onAppear {
            reloadZones()
        }
        .onChange(of: customStore.privacyZonesRevision) { _ in
            reloadZones()
        }
        .sheet(item: $editorTarget) { target in
            PrivacyZoneEditorSheet(
                editingZone: {
                    if case .edit(let z) = target { return z }
                    return nil
                }(),
                fallbackCenterGCJ02: CustomRideSessionHub.shared.currentLiveCoordinate().map {
                    GeoCoordMath.wgs84ToGcj02(NavigationGeoPoint(latitude: $0.latitude, longitude: $0.longitude))
                }
            ) {
                customStore.bumpPrivacyZonesRevision()
                reloadZones()
            }
        }
        .confirmationDialog(
            "删除隐私区域？",
            isPresented: Binding(
                get: { zonePendingDelete != nil },
                set: { if !$0 { zonePendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let z = zonePendingDelete {
                    deleteZone(z)
                }
                zonePendingDelete = nil
            }
            Button("取消", role: .cancel) {
                zonePendingDelete = nil
            }
        } message: {
            Text("删除「\(zonePendingDelete?.name ?? "")」后，对外分享将不再隐藏该区域内的轨迹。")
        }
        .alert(
            "操作失败",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func zoneRow(_ zone: PrivacyZone) -> some View {
        HStack(spacing: 12) {
            Button {
                editorTarget = .edit(zone)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(zone.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("半径 \(formattedRadius(zone.radiusMeters)) · 仅本机保存")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .disabled(!storageState.isHealthy)

            Spacer()

            Toggle("", isOn: Binding(
                get: { zone.isEnabled },
                set: { enabled in
                    toggleZone(zone, isEnabled: enabled)
                }
            ))
            .labelsHidden()
            .disabled(!storageState.isHealthy)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                zonePendingDelete = zone
            } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(!storageState.isHealthy)

            Button {
                editorTarget = .edit(zone)
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(.indigo)
            .disabled(!storageState.isHealthy)
        }
    }

    private func reloadZones() {
        let store = PrivacyZoneStore.shared
        storageState = store.storageState
        zones = store.allZones()
    }

    private func toggleZone(_ zone: PrivacyZone, isEnabled: Bool) {
        switch PrivacyZoneStore.shared.updateZone(id: zone.id, isEnabled: isEnabled) {
        case .success:
            customStore.bumpPrivacyZonesRevision()
            reloadZones()
        case .failure(let err):
            errorMessage = err.localizedDescription
            reloadZones()
        }
    }

    private func deleteZone(_ zone: PrivacyZone) {
        switch PrivacyZoneStore.shared.deleteZone(id: zone.id) {
        case .success:
            customStore.bumpPrivacyZonesRevision()
            reloadZones()
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }

    private var storageWarningDetail: String {
        switch storageState {
        case .healthy:
            return ""
        case .readFailed(let detail):
            return "读取隐私区域文件失败（\(detail)）。为防止泄露敏感位置，脱敏导出将阻止执行且不会覆盖原件。"
        case .corrupted(let detail):
            return "隐私区域文件已损坏（\(detail)）。为防止泄露敏感位置，脱敏导出将阻止执行且不会覆盖原件。"
        }
    }

    private func formattedRadius(_ meters: Double) -> String {
        if meters >= 1000.0 {
            return String(format: "%.2f km", meters / 1000.0)
        }
        return String(format: "%.0f m", meters)
    }
}

// MARK: - Zone Map Editor Sheet

private struct PrivacyZoneEditorSheet: View {
    let editingZone: PrivacyZone?
    let fallbackCenterGCJ02: NavigationGeoPoint?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var centerGCJ02: CLLocationCoordinate2D
    @State private var radiusMeters: Double
    @State private var isEnabled: Bool
    @State private var errorMessage: String?

    init(
        editingZone: PrivacyZone?,
        fallbackCenterGCJ02: NavigationGeoPoint?,
        onSaved: @escaping () -> Void
    ) {
        self.editingZone = editingZone
        self.fallbackCenterGCJ02 = fallbackCenterGCJ02
        self.onSaved = onSaved

        _name = State(initialValue: editingZone?.name ?? "")
        let initialCoord: CLLocationCoordinate2D
        if let z = editingZone {
            initialCoord = CLLocationCoordinate2D(
                latitude: z.displayCenterGCJ02.latitude,
                longitude: z.displayCenterGCJ02.longitude
            )
        } else if let fb = fallbackCenterGCJ02 {
            initialCoord = CLLocationCoordinate2D(latitude: fb.latitude, longitude: fb.longitude)
        } else {
            initialCoord = CLLocationCoordinate2D(latitude: 31.2304, longitude: 121.4737)
        }
        _centerGCJ02 = State(initialValue: initialCoord)
        _radiusMeters = State(initialValue: editingZone?.radiusMeters ?? 300.0)
        _isEnabled = State(initialValue: editingZone?.isEnabled ?? true)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("轻点地图设置隐私区域圆心（保存时自动转换为 WGS-84 坐标）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                InteractivePointPickerMapView(
                    coordinateGCJ02: $centerGCJ02,
                    circleRadiusMeters: radiusMeters
                )
                .frame(maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    TextField("区域名称（如：家、公司、小区）", text: $name)
                        .textFieldStyle(.roundedBorder)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("保护半径")
                                .font(.subheadline)
                            Spacer()
                            Text(radiusMeters >= 1000
                                 ? String(format: "%.2f km", radiusMeters / 1000.0)
                                 : String(format: "%.0f m", radiusMeters))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.indigo)
                        }
                        Slider(
                            value: $radiusMeters,
                            in: PrivacyZone.minRadiusMeters...PrivacyZone.maxRadiusMeters,
                            step: 50.0
                        )
                    }

                    Toggle("启用该隐私区域", isOn: $isEnabled)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .navigationTitle(editingZone == nil ? "新增隐私区域" : "编辑隐私区域")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveZone()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func saveZone() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请输入隐私区域名称。"
            return
        }

        let result: Result<PrivacyZone, PrivacyZoneStoreError>
        if let existing = editingZone {
            let wgs = GeoCoordMath.gcj02ToWgs84(
                NavigationGeoPoint(latitude: centerGCJ02.latitude, longitude: centerGCJ02.longitude)
            )
            result = PrivacyZoneStore.shared.updateZone(
                id: existing.id,
                name: trimmed,
                centerLatitudeWGS84: wgs.latitude,
                centerLongitudeWGS84: wgs.longitude,
                radiusMeters: radiusMeters,
                isEnabled: isEnabled
            )
        } else {
            result = PrivacyZoneStore.shared.addZoneFromGCJ02(
                name: trimmed,
                centerLatitudeGCJ02: centerGCJ02.latitude,
                centerLongitudeGCJ02: centerGCJ02.longitude,
                radiusMeters: radiusMeters,
                isEnabled: isEnabled
            )
        }

        switch result {
        case .success:
            onSaved()
            dismiss()
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}
#endif
