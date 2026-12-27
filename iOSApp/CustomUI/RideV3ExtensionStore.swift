// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import Foundation
import SwiftUI

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Sidecar V3 metadata & preferences store persisted in UserDefaults (zero mutation to RecordedTrip V1/V2 JSON schema).
final class RideV3ExtensionStore: ObservableObject {
    static let shared = RideV3ExtensionStore()

    private enum Keys {
        static let tripMetadata = "custom.rideV3.tripMetadata.v1"
        static let manualRoutes = "custom.rideV3.manualRoutes.v1"
        static let maintenanceReminders = "custom.rideV3.maintenanceReminders.v1"
        static let electricityPrice = "custom.rideV3.electricityPricePerKwh.v1"
        static let chargingEfficiency = "custom.rideV3.chargingEfficiency.v1"
        static let electricityCostEnabled = "custom.rideV3.electricityCostEnabled.v1"
    }

    let sidecarStore: RideTripSidecarStore
    @Published var metadataByTripId: [String: RideTripSidecarMetadata] = [:]
    @Published private(set) var metadataRevision: UInt64 = 0
    @Published var manualRoutes: [RideManualRouteDefinition] = []
    @Published var maintenanceReminders: [RideMaintenanceReminder] = []

    @Published var electricityPricePerKwh: Double {
        didSet {
            let clamped = min(10.0, max(0.0, electricityPricePerKwh.isFinite ? electricityPricePerKwh : 1.60))
            if clamped != electricityPricePerKwh { electricityPricePerKwh = clamped; return }
            UserDefaults.standard.set(clamped, forKey: Keys.electricityPrice)
        }
    }

    @Published var chargingEfficiency: Double {
        didSet {
            let clamped = min(1.0, max(0.50, chargingEfficiency.isFinite ? chargingEfficiency : 0.88))
            if clamped != chargingEfficiency { chargingEfficiency = clamped; return }
            UserDefaults.standard.set(clamped, forKey: Keys.chargingEfficiency)
        }
    }

    @Published var electricityCostEnabled: Bool {
        didSet {
            UserDefaults.standard.set(electricityCostEnabled, forKey: Keys.electricityCostEnabled)
        }
    }

    private init() {
        let ud = UserDefaults.standard
        let t = RideAnalyticsThresholds.default
        self.sidecarStore = RideTripSidecarStore(userDefaults: ud, storageKey: Keys.tripMetadata)
        self.electricityPricePerKwh = ud.object(forKey: Keys.electricityPrice) != nil
            ? min(10.0, max(0.0, ud.double(forKey: Keys.electricityPrice)))
            : t.defaultElectricityPricePerKwh
        self.chargingEfficiency = ud.object(forKey: Keys.chargingEfficiency) != nil
            ? min(1.0, max(0.50, ud.double(forKey: Keys.chargingEfficiency)))
            : t.defaultChargingEfficiency
        self.electricityCostEnabled = ud.object(forKey: Keys.electricityCostEnabled) != nil
            ? ud.bool(forKey: Keys.electricityCostEnabled)
            : true

        self.metadataByTripId = self.sidecarStore.allMetadata()
        if let data = ud.data(forKey: Keys.manualRoutes) {
            do {
                self.manualRoutes = try JSONDecoder().decode([RideManualRouteDefinition].self, from: data)
            } catch {
                CustomDiagnosticLogStore.shared.log(
                    level: .warn,
                    module: .themeExt,
                    event: "ride_v3_decode_failed",
                    message: "Failed to decode persisted manual routes: \(error.localizedDescription)",
                    kv: ["key": "manualRoutes", "error": error.localizedDescription]
                )
            }
        }
        if let data = ud.data(forKey: Keys.maintenanceReminders) {
            do {
                let decoded = try JSONDecoder().decode([RideMaintenanceReminder].self, from: data)
                self.maintenanceReminders = decoded.isEmpty ? RideMaintenanceReminder.defaultReminders : decoded
            } catch {
                CustomDiagnosticLogStore.shared.log(
                    level: .warn,
                    module: .themeExt,
                    event: "ride_v3_decode_failed",
                    message: "Failed to decode persisted maintenance reminders: \(error.localizedDescription)",
                    kv: ["key": "maintenanceReminders", "error": error.localizedDescription]
                )
                self.maintenanceReminders = RideMaintenanceReminder.defaultReminders
            }
        } else {
            self.maintenanceReminders = RideMaintenanceReminder.defaultReminders
        }
    }

    func bumpMetadataRevision() {
        metadataByTripId = sidecarStore.allMetadata()
        metadataRevision &+= 1
    }

    func powerEnergyConfig() -> RidePowerEnergyConfig {
        RidePowerEnergyConfig(
            electricityPricePerKwh: electricityPricePerKwh,
            chargingEfficiency: chargingEfficiency,
            electricityCostEnabled: electricityCostEnabled
        )
    }

    func metadata(for tripId: String) -> RideTripSidecarMetadata {
        metadataByTripId[tripId] ?? sidecarStore.metadata(for: tripId)
    }

    func reloadMetadataFromSidecarStore() {
        metadataByTripId = sidecarStore.allMetadata()
        metadataRevision &+= 1
    }

    func updateMetadata(for tripId: String, mutate: (inout RideTripSidecarMetadata) -> Void) {
        let updated = sidecarStore.updateMetadata(for: tripId, mutate: mutate)
        metadataByTripId[tripId] = updated
        syncStandaloneVehicleProfileIfPresent(from: updated)
        metadataRevision &+= 1
    }

    /// Production write path (V3-03 Rev 3): consumes ONLY the trip's own captured historical battery snapshot
    /// from `coordinator` (never reading live/current battery config at save-callback time).
    @discardableResult
    func consumeSessionBatterySnapshot(
        sessionId: String,
        from coordinator: RideSessionBatterySnapshotCoordinator
    ) -> Bool {
        let didBind = coordinator.consumeAndBindIfEligible(sessionId: sessionId, into: sidecarStore)
        if didBind {
            metadataByTripId = sidecarStore.allMetadata()
            if let meta = metadataByTripId[sessionId] {
                syncStandaloneVehicleProfileIfPresent(from: meta)
            }
            metadataRevision &+= 1
        }
        return didBind
    }

    /// Direct sidecar binding helper (strictly immutable once bound).
    @discardableResult
    func bindConfirmedBatterySnapshotIfAbsent(
        forTripId tripId: String,
        deviceUUID: String?,
        profile: CustomBatteryPackProfile?,
        customLabel: String? = nil
    ) -> Bool {
        let didBind = sidecarStore.bindConfirmedBatterySnapshotIfAbsent(
            forTripId: tripId,
            deviceUUID: deviceUUID,
            profile: profile,
            customLabel: customLabel
        )
        if didBind {
            metadataByTripId = sidecarStore.allMetadata()
            if let meta = metadataByTripId[tripId] {
                syncStandaloneVehicleProfileIfPresent(from: meta)
            }
            metadataRevision &+= 1
        }
        return didBind
    }

    private func syncStandaloneVehicleProfileIfPresent(from meta: RideTripSidecarMetadata) {
        guard let rawUUID = meta.batteryDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawUUID.isEmpty else {
            return
        }
        let parts = [
            meta.vehicleSnapshotName?.trimmingCharacters(in: .whitespacesAndNewlines),
            meta.batterySnapshotLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        ].compactMap { ($0?.isEmpty == false) ? $0 : nil }
        guard !parts.isEmpty else { return }
        let label = parts.joined(separator: " · ")
        if VehicleProfileRegistryStore.shared.displayName(for: rawUUID) == nil {
            VehicleProfileRegistryStore.shared.upsert(vehicleKey: rawUUID, displayName: label)
        }
    }

    func toggleTag(_ tag: String, for tripId: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateMetadata(for: tripId) { meta in
            if let idx = meta.tags.firstIndex(of: trimmed) {
                meta.tags.remove(at: idx)
            } else {
                meta.tags.append(trimmed)
            }
        }
    }

    var allKnownTags: [String] {
        let defaults = ["通勤", "跑山", "夜骑", "测极速", "续航测试", "雨天"]
        let used = metadataByTripId.values.flatMap(\.tags)
        return Array(Set(defaults + used)).sorted()
    }

    var allKnownVehicleNames: [String] {
        Array(Set(metadataByTripId.values.compactMap(\.vehicleSnapshotName).filter { !$0.isEmpty })).sorted()
    }

    var allKnownBatteryLabels: [String] {
        Array(Set(metadataByTripId.values.compactMap(\.batterySnapshotLabel).filter { !$0.isEmpty })).sorted()
    }

    /// 汇总项目内已记录的车辆标识映射（deviceUUID -> 车辆/电池显示名称），供完整备份包导出与停车寻车展示复用。
    /// 优先合并独立持久化 `VehicleProfileRegistryStore`（支持跨重启与恢复独立档案），再补全 sidecar 衍生名称。
    func buildVehicleProfilesMap() -> [String: String] {
        var result: [String: String] = [:]
        for meta in metadataByTripId.values {
            guard let rawUUID = meta.batteryDeviceUUID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawUUID.isEmpty else {
                continue
            }
            let key = rawUUID.uppercased()
            let parts = [
                meta.vehicleSnapshotName?.trimmingCharacters(in: .whitespacesAndNewlines),
                meta.batterySnapshotLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            ].compactMap { ($0?.isEmpty == false) ? $0 : nil }
            guard !parts.isEmpty else { continue }
            let label = parts.joined(separator: " · ")
            if let existing = result[key] {
                if label.count > existing.count {
                    result[key] = label
                }
            } else {
                result[key] = label
            }
        }
        for (key, displayName) in VehicleProfileRegistryStore.shared.allDisplayNamesMap() {
            result[key] = displayName
        }
        return result
    }

    /// 将停车记录/备份中的 `vehicleKey` 映射为人类可读的车辆名称，缺失时提供友好兜底。
    func vehicleDisplayName(forVehicleKey key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == ParkingLocationStore.defaultVehicleKey {
            return "默认车辆"
        }
        let normalized = trimmed.uppercased()
        if let persisted = VehicleProfileRegistryStore.shared.displayName(for: normalized), !persisted.isEmpty {
            return persisted
        }
        if let mapped = buildVehicleProfilesMap()[normalized], !mapped.isEmpty {
            return mapped
        }
        if trimmed.count > 12 {
            return "车辆 \(trimmed.prefix(8))"
        }
        return trimmed
    }

    func addManualRoute(name: String, representativeTripId: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        manualRoutes.removeAll { $0.representativeTripId == representativeTripId }
        manualRoutes.insert(RideManualRouteDefinition(name: trimmed, representativeTripId: representativeTripId), at: 0)
        persistManualRoutes()
    }

    func deleteManualRoute(id: String) {
        manualRoutes.removeAll { $0.id == id }
        persistManualRoutes()
    }

    func markMaintenanceServiced(id: String, currentCumulativeKm: Double) {
        guard let idx = maintenanceReminders.firstIndex(where: { $0.id == id }) else { return }
        maintenanceReminders[idx].lastServiceOdometerKm = max(0.0, currentCumulativeKm)
        persistMaintenance()
    }

    func addMaintenanceReminder(title: String, intervalKm: Double, currentCumulativeKm: Double, notes: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        maintenanceReminders.append(RideMaintenanceReminder(
            title: trimmed, intervalKm: intervalKm, lastServiceOdometerKm: currentCumulativeKm, notes: notes
        ))
        persistMaintenance()
    }

    func deleteMaintenanceReminder(id: String) {
        maintenanceReminders.removeAll { $0.id == id }
        persistMaintenance()
    }

    private func persistTripMetadata() {
        do {
            let encoded = try JSONEncoder().encode(metadataByTripId)
            UserDefaults.standard.set(encoded, forKey: Keys.tripMetadata)
        } catch {
            CustomDiagnosticLogStore.shared.log(
                level: .warn,
                module: .themeExt,
                event: "ride_v3_encode_failed",
                message: "Failed to encode trip metadata: \(error.localizedDescription)",
                kv: ["key": "tripMetadata", "error": error.localizedDescription]
            )
        }
    }

    private func persistManualRoutes() {
        do {
            let encoded = try JSONEncoder().encode(manualRoutes)
            UserDefaults.standard.set(encoded, forKey: Keys.manualRoutes)
        } catch {
            CustomDiagnosticLogStore.shared.log(
                level: .warn,
                module: .themeExt,
                event: "ride_v3_encode_failed",
                message: "Failed to encode manual routes: \(error.localizedDescription)",
                kv: ["key": "manualRoutes", "error": error.localizedDescription]
            )
        }
    }

    private func persistMaintenance() {
        do {
            let encoded = try JSONEncoder().encode(maintenanceReminders)
            UserDefaults.standard.set(encoded, forKey: Keys.maintenanceReminders)
        } catch {
            CustomDiagnosticLogStore.shared.log(
                level: .warn,
                module: .themeExt,
                event: "ride_v3_encode_failed",
                message: "Failed to encode maintenance reminders: \(error.localizedDescription)",
                kv: ["key": "maintenanceReminders", "error": error.localizedDescription]
            )
        }
    }
}
#endif
