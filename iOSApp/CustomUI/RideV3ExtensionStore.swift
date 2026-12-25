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

    private let sidecarStore: RideTripSidecarStore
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

    func updateMetadata(for tripId: String, mutate: (inout RideTripSidecarMetadata) -> Void) {
        let updated = sidecarStore.updateMetadata(for: tripId, mutate: mutate)
        metadataByTripId[tripId] = updated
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
            metadataRevision &+= 1
        }
        return didBind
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
