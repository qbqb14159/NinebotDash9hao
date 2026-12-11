// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Immutable rolling energy consumption & dynamic range metrics produced by `CustomRideSessionHub`.
public struct CustomEnergyMetrics: Equatable, Sendable {
    /// Rolling 3–5 km energy consumption in Wh/km (`nil` until >= 0.3 km is accumulated).
    public var whPerKm: Double?
    /// Dynamic remaining range in km computed from remaining Wh / rolling Wh/km (`nil` when unavailable).
    public var dynamicRangeKm: Double?
    /// Total positive drive energy consumed in this session (Wh).
    public var consumedWh: Double
    /// Total regenerative braking energy recovered in this session (Wh).
    public var regenWh: Double
    /// Accumulated calibrated trip distance in this session (km).
    public var sessionDistanceKm: Double
    /// Distance span currently inside the rolling Wh/km window (km).
    public var windowDistanceKm: Double

    public init(
        whPerKm: Double? = nil,
        dynamicRangeKm: Double? = nil,
        consumedWh: Double = 0,
        regenWh: Double = 0,
        sessionDistanceKm: Double = 0,
        windowDistanceKm: Double = 0
    ) {
        self.whPerKm = whPerKm
        self.dynamicRangeKm = dynamicRangeKm
        self.consumedWh = consumedWh
        self.regenWh = regenWh
        self.sessionDistanceKm = sessionDistanceKm
        self.windowDistanceKm = windowDistanceKm
    }

    /// Compact single-line label for the top-right header of `PowerWaveformOverlay`,
    /// e.g. `"31 Wh/km · 剩 46 km"` or `"-- Wh/km"`.
    public var compactOverlayLabel: String {
        guard let wh = whPerKm, wh.isFinite, wh > 0 else {
            return "-- Wh/km"
        }
        let whInt = Int(wh.rounded())
        if let range = dynamicRangeKm, range.isFinite, range >= 0 {
            return "\(whInt) Wh/km · 剩 \(Int(range.rounded())) km"
        }
        return "\(whInt) Wh/km"
    }
}

/// Reason why the 5-second debounced power-off auto-stop triggered.
public enum PowerOffAutoStopReason: String, Codable, Equatable, Sendable {
    case bleDisconnected = "ble_disconnected"
    case vehiclePoweredOff = "vehicle_powered_off"

    public var displayText: String {
        switch self {
        case .bleDisconnected: return "原车蓝牙断连"
        case .vehiclePoweredOff: return "车辆已熄火"
        }
    }
}

/// Compact archived summary of a completed ride session (used by #10 auto-archive and Stage 2 TripRecorderStore).
public struct CustomTripArchiveSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let startedAt: TimeInterval
    public let endedAt: TimeInterval
    public let distanceKm: Double
    public let durationSec: TimeInterval
    public let maxSpeedKmh: Double
    public let avgSpeedKmh: Double
    public let peakPowerWatts: Double
    public let peakRegenWatts: Double
    public let consumedWh: Double
    public let regenWh: Double
    public let avgWhPerKm: Double?
    public let maxCellDeltaMv: Int?
    public let maxCellTempC: Double?
    public let maxMosTempC: Double?
    public let archiveReason: String

    public init(
        id: String = UUID().uuidString,
        startedAt: TimeInterval,
        endedAt: TimeInterval,
        distanceKm: Double,
        durationSec: TimeInterval,
        maxSpeedKmh: Double,
        avgSpeedKmh: Double,
        peakPowerWatts: Double,
        peakRegenWatts: Double,
        consumedWh: Double,
        regenWh: Double,
        avgWhPerKm: Double?,
        maxCellDeltaMv: Int?,
        maxCellTempC: Double?,
        maxMosTempC: Double?,
        archiveReason: String
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.distanceKm = distanceKm
        self.durationSec = durationSec
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.consumedWh = consumedWh
        self.regenWh = regenWh
        self.avgWhPerKm = avgWhPerKm
        self.maxCellDeltaMv = maxCellDeltaMv
        self.maxCellTempC = maxCellTempC
        self.maxMosTempC = maxMosTempC
        self.archiveReason = archiveReason
    }
}

/// Session-scoped YYBMS & power extremes for #5 YYBMS Health Detail view.
public struct CustomSessionBMSExtremes: Equatable, Sendable {
    public var maxCellDeltaMv: Int?
    public var maxCellTempC: Double?
    public var maxMosTempC: Double?
    public var peakPowerWatts: Double
    public var peakRegenWatts: Double
    public var peakDischargeCurrentA: Double
    public var peakChargeCurrentA: Double

    public init(
        maxCellDeltaMv: Int? = nil,
        maxCellTempC: Double? = nil,
        maxMosTempC: Double? = nil,
        peakPowerWatts: Double = 0,
        peakRegenWatts: Double = 0,
        peakDischargeCurrentA: Double = 0,
        peakChargeCurrentA: Double = 0
    ) {
        self.maxCellDeltaMv = maxCellDeltaMv
        self.maxCellTempC = maxCellTempC
        self.maxMosTempC = maxMosTempC
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.peakDischargeCurrentA = peakDischargeCurrentA
        self.peakChargeCurrentA = peakChargeCurrentA
    }
}

/// Result emitted once when 5-second power-off / BLE-disconnect debounce confirms.
public struct PowerOffAutoStopAction: Equatable, Sendable {
    public let shouldStopStreaming: Bool
    public let reason: PowerOffAutoStopReason
    public let archivedTrip: CustomTripArchiveSummary?
    public let recordedTrip: RecordedTrip?

    public init(
        shouldStopStreaming: Bool,
        reason: PowerOffAutoStopReason,
        archivedTrip: CustomTripArchiveSummary?,
        recordedTrip: RecordedTrip? = nil
    ) {
        self.shouldStopStreaming = shouldStopStreaming
        self.reason = reason
        self.archivedTrip = archivedTrip
        self.recordedTrip = recordedTrip
    }
}

/// Configuration for `CustomRideSessionHub`.
public struct CustomRideSessionConfig: Equatable, Sendable {
    /// Fallback nominal pack capacity (Wh) when BMS does not report `designCapacityAh`.
    public var fallbackNominalPackWh: Double = 2160.0
    /// Enable automatic stop-streaming & trip archiving after vehicle power-off / BLE disconnect.
    /// Explicitly NEVER auto-starts streaming on wake-up.
    public var autoStopOnPowerOffEnabled: Bool = true
    /// Debounce confirmation window before triggering stop-streaming & trip archive (seconds).
    public var powerOffDebounceSec: TimeInterval = 5.0
    /// Minimum trip distance (km) to keep when archiving (shorter moves are discarded).
    public var minimumArchiveDistanceKm: Double = 0.10

    public init(
        fallbackNominalPackWh: Double = 2160.0,
        autoStopOnPowerOffEnabled: Bool = true,
        powerOffDebounceSec: TimeInterval = 5.0,
        minimumArchiveDistanceKm: Double = 0.10
    ) {
        self.fallbackNominalPackWh = fallbackNominalPackWh
        self.autoStopOnPowerOffEnabled = autoStopOnPowerOffEnabled
        self.powerOffDebounceSec = powerOffDebounceSec
        self.minimumArchiveDistanceKm = minimumArchiveDistanceKm
    }
}

/// Unified, zero-conflict ride telemetry & session hub.
///
/// Responsibilities (Stage 1):
/// - Integrates YYBMS / vehicle power with deadband (`±15W`) & `NaN/Inf` filtering into `consumedWh` / `regenWh`.
/// - Maintains a 3–5 km rolling distance window to compute stable `Wh/km` (`--` below 0.3 km) and dynamic range (km).
/// - Caches latest YYBMS telemetry & session extremes for `SafetyGuardianOverlay` (#2) and future Stage 2 views.
/// - Runs a 5-second debounced power-off / BLE-disconnect monitor (#10) that stops streaming and archives the trip.
public final class CustomRideSessionHub: @unchecked Sendable {
    public static let shared = CustomRideSessionHub()

    public static let powerDeadbandWatts: Double = 15.0
    public static let maxIntegrationDtSec: TimeInterval = 5.0
    public static let minWindowDistanceKm: Double = 0.30
    public static let maxWindowDistanceKm: Double = 5.00
    public static let windowSampleStepKm: Double = 0.02
    public static let minReasonableWhPerKm: Double = 5.0
    public static let maxReasonableWhPerKm: Double = 250.0
    public static let maxReasonableRangeKm: Double = 500.0
    public static let rideStartSpeedThresholdKmh: Double = 3.0
    public static let trackSampleIntervalSec: TimeInterval = 1.0
    public static let trackSampleMinDisplacementMeters: Double = 5.0
    public static let maxTrackPointsPerSession: Int = 20_000

    private struct EnergyWindowSample {
        let cumKm: Double
        let cumConsumedWh: Double
        let cumRegenWh: Double
    }

    private let lock = NSLock()

    // Configuration
    private var _config = CustomRideSessionConfig()

    // Latest BMS snapshot observed from DashboardController / CustomUI
    private var _bmsTelemetry: BMSTelemetry?
    private var _bmsConnected: Bool = false
    private var _bmsUpdatedAt: TimeInterval?

    // Energy & rolling window state
    private var lastFrameTimestamp: TimeInterval?
    private var lastTripDistanceKm: Double?
    private var sessionDistanceKm: Double = 0.0
    private var consumedWh: Double = 0.0
    private var regenWh: Double = 0.0
    private var energyWindow: [EnergyWindowSample] = [EnergyWindowSample(cumKm: 0, cumConsumedWh: 0, cumRegenWh: 0)]
    private var latestMetrics = CustomEnergyMetrics()

    // Session summary & extremes tracking
    private var sessionActive: Bool = false
    private var sessionStartedAt: TimeInterval?
    private var sessionMaxSpeedKmh: Double = 0.0
    private var sessionPeakPowerW: Double = 0.0
    private var sessionPeakRegenW: Double = 0.0
    private var sessionPeakDischargeCurrentA: Double = 0.0
    private var sessionPeakChargeCurrentA: Double = 0.0
    private var sessionMaxCellDeltaMv: Int?
    private var sessionMaxCellTempC: Double?
    private var sessionMaxMosTempC: Double?
    private var archivedTripsHistory: [CustomTripArchiveSummary] = []

    // Stage 2 Blackbox live coordinate & downsampled trajectory
    private var latestCoordinate: (latitude: Double, longitude: Double, altitudeMeters: Double)?
    private var sessionTrackPoints: [TripTrackPoint] = []

    // #10 Power-off / BLE-disconnect 5s debounce state
    private var hasSeenActiveVehicle: Bool = false
    private var pendingPowerOffSince: TimeInterval?
    private var pendingPowerOffReason: PowerOffAutoStopReason?
    private var hasTriggeredForCurrentOff: Bool = false

    // Optional archive listeners (Stage 2 TripRecorderStore / CustomFeatureStore)
    private var _onTripArchived: ((CustomTripArchiveSummary) -> Void)?
    private var _onRecordedTripArchived: ((RecordedTrip) -> Void)?

    public init(config: CustomRideSessionConfig = CustomRideSessionConfig()) {
        self._config = config
    }

    public var config: CustomRideSessionConfig {
        get { lock.withLock { _config } }
        set { lock.withLock { _config = newValue } }
    }

    public func setOnTripArchived(_ handler: ((CustomTripArchiveSummary) -> Void)?) {
        lock.withLock { _onTripArchived = handler }
    }

    public func setOnRecordedTripArchived(_ handler: ((RecordedTrip) -> Void)?) {
        lock.withLock { _onRecordedTripArchived = handler }
    }

    public var latestEnergyMetrics: CustomEnergyMetrics {
        lock.withLock { latestMetrics }
    }

    public var archivedTrips: [CustomTripArchiveSummary] {
        lock.withLock { archivedTripsHistory }
    }

    public var isPowerOffCountdownActive: Bool {
        lock.withLock { pendingPowerOffSince != nil }
    }

    public var currentSessionTrackPointCount: Int {
        lock.withLock { sessionTrackPoints.count }
    }

    public var currentSessionDistanceKm: Double {
        lock.withLock { sessionDistanceKm }
    }

    /// Returns session-scoped BMS & power extremes for the YYBMS Health Detail page (#5).
    public func currentSessionBMSExtremes() -> CustomSessionBMSExtremes {
        lock.withLock {
            CustomSessionBMSExtremes(
                maxCellDeltaMv: sessionMaxCellDeltaMv,
                maxCellTempC: sessionMaxCellTempC,
                maxMosTempC: sessionMaxMosTempC,
                peakPowerWatts: sessionPeakPowerW,
                peakRegenWatts: sessionPeakRegenW,
                peakDischargeCurrentA: sessionPeakDischargeCurrentA,
                peakChargeCurrentA: sessionPeakChargeCurrentA
            )
        }
    }

    /// Updates the latest WGS-84 GPS coordinate observed by the app layer (for #6 Blackbox track sampling).
    public func updateLiveCoordinate(
        latitude: Double?,
        longitude: Double?,
        altitudeMeters: Double = 0
    ) {
        lock.withLock {
            if let lat = latitude, let lon = longitude,
               TripGeoMath.isValidCoordinate(latitude: lat, longitude: lon) {
                latestCoordinate = (lat, lon, altitudeMeters.isFinite ? altitudeMeters : 0)
            } else {
                latestCoordinate = nil
            }
        }
    }

    /// Resets rolling energy metrics and active session accumulators (e.g. manual trip reset).
    public func resetSession() {
        lock.withLock {
            resetSessionLocked()
        }
    }

    /// Updates the latest YYBMS telemetry observed from the app layer (read-only, zero upstream intrusion).
    public func updateBMSTelemetry(
        _ telemetry: BMSTelemetry,
        connected: Bool,
        at timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        lock.withLock {
            _bmsConnected = connected
            if connected {
                _bmsTelemetry = telemetry
                _bmsUpdatedAt = timestamp
                updateSessionBMSExtremesLocked(telemetry)
            } else {
                _bmsTelemetry = nil
                _bmsUpdatedAt = nil
            }
        }
    }

    /// Returns the latest cached BMS telemetry and connection status.
    public func currentBMSState() -> (telemetry: BMSTelemetry?, connected: Bool) {
        lock.withLock { (_bmsTelemetry, _bmsConnected) }
    }

    /// Ingests a per-frame `TelemetrySnapshot` (invoked by `CustomOverlayHub.drawPostFrame` or tests)
    /// and returns the updated `CustomEnergyMetrics`.
    @discardableResult
    public func ingestRenderSnapshot(
        _ snapshot: TelemetrySnapshot,
        isStreaming: Bool = false
    ) -> CustomEnergyMetrics {
        let ts = snapshot.timestamp.timeIntervalSince1970
        return lock.withLock {
            // Auto-start session once streaming or moving > 3 km/h (non-simulated or simulated preview).
            if !sessionActive && (isStreaming || snapshot.dashboardConnected || snapshot.speedKmh > Self.rideStartSpeedThresholdKmh) {
                sessionActive = true
                sessionStartedAt = ts
                if let bms = _bmsTelemetry, _bmsConnected {
                    updateSessionBMSExtremesLocked(bms)
                }
            }

            let effectivePower = resolvePowerWattsLocked(snapshot: snapshot)

            if let prevTs = lastFrameTimestamp {
                let dt = ts - prevTs
                if dt < 0 {
                    // Backward clock jump (e.g. simulator restart) -> reset cleanly
                    resetSessionLocked()
                    lastFrameTimestamp = ts
                    lastTripDistanceKm = snapshot.tripDistanceKm
                    return latestMetrics
                }
                if dt > 0 && dt <= Self.maxIntegrationDtSec {
                    // 1. Power integration with ±15W deadband and NaN/Inf rejection
                    if let p = effectivePower, p.isFinite {
                        if p > Self.powerDeadbandWatts {
                            consumedWh += (p * dt) / 3600.0
                            sessionPeakPowerW = max(sessionPeakPowerW, p)
                        } else if p < -Self.powerDeadbandWatts {
                            regenWh += (abs(p) * dt) / 3600.0
                            sessionPeakRegenW = max(sessionPeakRegenW, abs(p))
                        }
                    }

                    // 2. Distance accumulation: prefer calibrated tripDistanceKm delta, fallback to speed * dt
                    var deltaKm = 0.0
                    if let prevDist = lastTripDistanceKm,
                       snapshot.tripDistanceKm.isFinite,
                       snapshot.tripDistanceKm >= prevDist {
                        let d = snapshot.tripDistanceKm - prevDist
                        if d > 0 && d < 2.0 {
                            deltaKm = d
                        }
                    }
                    if deltaKm == 0.0, snapshot.speedKmh.isFinite, snapshot.speedKmh > 0.5 {
                        deltaKm = (snapshot.speedKmh * dt) / 3600.0
                    }

                    if deltaKm > 0 {
                        sessionDistanceKm += deltaKm
                        if let lastPt = energyWindow.last,
                           sessionDistanceKm - lastPt.cumKm >= Self.windowSampleStepKm {
                            energyWindow.append(
                                EnergyWindowSample(
                                    cumKm: sessionDistanceKm,
                                    cumConsumedWh: consumedWh,
                                    cumRegenWh: regenWh
                                )
                            )
                            trimEnergyWindowLocked()
                        }
                    }
                }
            }

            lastFrameTimestamp = ts
            if snapshot.tripDistanceKm.isFinite {
                lastTripDistanceKm = snapshot.tripDistanceKm
            }
            if snapshot.speedKmh.isFinite {
                sessionMaxSpeedKmh = max(sessionMaxSpeedKmh, snapshot.speedKmh)
            }
            if snapshot.peakPowerWatts.isFinite {
                sessionPeakPowerW = max(sessionPeakPowerW, snapshot.peakPowerWatts)
            }
            if snapshot.peakRegenWatts.isFinite {
                sessionPeakRegenW = max(sessionPeakRegenW, snapshot.peakRegenWatts)
            }

            if sessionActive, !snapshot.isSimulated, let coord = latestCoordinate {
                let alt = snapshot.altitudeMeters.isFinite && abs(snapshot.altitudeMeters) > 0.01
                    ? snapshot.altitudeMeters
                    : coord.altitudeMeters
                let cellDelta = _bmsConnected ? _bmsTelemetry?.deltaCellMillivolts : nil
                appendTrackPointIfNeededLocked(
                    timestamp: ts,
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    altitudeMeters: alt,
                    speedKmh: snapshot.speedKmh.isFinite ? max(0.0, snapshot.speedKmh) : 0.0,
                    powerWatts: effectivePower,
                    cellDeltaMv: cellDelta
                )
            }

            latestMetrics = computeEnergyMetricsLocked(snapshot: snapshot)
            return latestMetrics
        }
    }

    /// Evaluates the #10 power-off / BLE-disconnect 5-second debounced auto-stop state machine.
    ///
    /// Guarantees:
    /// - NEVER auto-starts streaming.
    /// - Ignored during demo/simulated rides.
    /// - Reconnecting or restoring main power within 5 seconds cancels the pending stop.
    /// - Triggers at most once per power-off cycle until the vehicle is seen online again.
    public func evaluatePowerOffAutoStop(
        isStreaming: Bool,
        bleConnected: Bool,
        vehicleMainPowerOn: Bool?,
        isSimulated: Bool,
        at now: TimeInterval
    ) -> PowerOffAutoStopAction? {
        var archivedCallback: ((CustomTripArchiveSummary) -> Void)?
        var archivedToNotify: CustomTripArchiveSummary?
        var recordedCallback: ((RecordedTrip) -> Void)?
        var recordedToNotify: RecordedTrip?

        let action: PowerOffAutoStopAction? = lock.withLock {
            guard !isSimulated else {
                pendingPowerOffSince = nil
                pendingPowerOffReason = nil
                return nil
            }

            let vehicleOnline = bleConnected && (vehicleMainPowerOn != false)
            if vehicleOnline {
                hasSeenActiveVehicle = true
                pendingPowerOffSince = nil
                pendingPowerOffReason = nil
                hasTriggeredForCurrentOff = false
                return nil
            }

            guard _config.autoStopOnPowerOffEnabled else {
                pendingPowerOffSince = nil
                pendingPowerOffReason = nil
                return nil
            }

            guard hasSeenActiveVehicle, !hasTriggeredForCurrentOff else {
                return nil
            }

            let reason: PowerOffAutoStopReason = !bleConnected ? .bleDisconnected : .vehiclePoweredOff

            if let since = pendingPowerOffSince {
                if now < since {
                    pendingPowerOffSince = now
                    pendingPowerOffReason = reason
                    return nil
                }
                if now - since >= max(0.5, _config.powerOffDebounceSec) {
                    hasTriggeredForCurrentOff = true
                    let finalReason = pendingPowerOffReason ?? reason
                    pendingPowerOffSince = nil
                    pendingPowerOffReason = nil

                    let archived = archiveCurrentSessionLocked(at: now, reason: finalReason.rawValue)
                    var recorded: RecordedTrip? = nil
                    if let archived {
                        archivedTripsHistory.insert(archived, at: 0)
                        if archivedTripsHistory.count > 50 {
                            archivedTripsHistory.removeLast(archivedTripsHistory.count - 50)
                        }
                        archivedCallback = _onTripArchived
                        archivedToNotify = archived
                        let fullTrip = RecordedTrip(summary: archived, trackPoints: sessionTrackPoints)
                        recorded = fullTrip
                        recordedCallback = _onRecordedTripArchived
                        recordedToNotify = fullTrip
                    }
                    resetSessionLocked()

                    return PowerOffAutoStopAction(
                        shouldStopStreaming: isStreaming,
                        reason: finalReason,
                        archivedTrip: archived,
                        recordedTrip: recorded
                    )
                }
                return nil
            } else {
                pendingPowerOffSince = now
                pendingPowerOffReason = reason
                return nil
            }
        }

        if let trip = archivedToNotify, let cb = archivedCallback {
            cb(trip)
        }
        if let rec = recordedToNotify, let rcb = recordedCallback {
            rcb(rec)
        }
        return action
    }

    /// Manually archives the current session (if >= minimum distance) and resets accumulators.
    @discardableResult
    public func finalizeAndArchiveCurrentSession(
        at now: TimeInterval = Date().timeIntervalSince1970,
        reason: String = "manual"
    ) -> CustomTripArchiveSummary? {
        finalizeAndArchiveRecordedTrip(at: now, reason: reason)?.summary
    }

    /// Manually archives the current session with its full downsampled track (if >= minimum distance)
    /// and resets accumulators.
    @discardableResult
    public func finalizeAndArchiveRecordedTrip(
        at now: TimeInterval = Date().timeIntervalSince1970,
        reason: String = "manual"
    ) -> RecordedTrip? {
        var summaryCallback: ((CustomTripArchiveSummary) -> Void)?
        var recordedCallback: ((RecordedTrip) -> Void)?
        let recorded: RecordedTrip? = lock.withLock {
            let archived = archiveCurrentSessionLocked(at: now, reason: reason)
            var result: RecordedTrip? = nil
            if let archived {
                archivedTripsHistory.insert(archived, at: 0)
                if archivedTripsHistory.count > 50 {
                    archivedTripsHistory.removeLast(archivedTripsHistory.count - 50)
                }
                let fullTrip = RecordedTrip(summary: archived, trackPoints: sessionTrackPoints)
                result = fullTrip
                summaryCallback = _onTripArchived
                recordedCallback = _onRecordedTripArchived
            }
            resetSessionLocked()
            return result
        }
        if let recorded {
            summaryCallback?(recorded.summary)
            recordedCallback?(recorded)
        }
        return recorded
    }

    // MARK: - Private Helpers (lock held)

    private func resetSessionLocked() {
        lastFrameTimestamp = nil
        lastTripDistanceKm = nil
        sessionDistanceKm = 0.0
        consumedWh = 0.0
        regenWh = 0.0
        energyWindow = [EnergyWindowSample(cumKm: 0, cumConsumedWh: 0, cumRegenWh: 0)]
        latestMetrics = CustomEnergyMetrics()
        sessionActive = false
        sessionStartedAt = nil
        sessionMaxSpeedKmh = 0.0
        sessionPeakPowerW = 0.0
        sessionPeakRegenW = 0.0
        sessionPeakDischargeCurrentA = 0.0
        sessionPeakChargeCurrentA = 0.0
        sessionMaxCellDeltaMv = nil
        sessionMaxCellTempC = nil
        sessionMaxMosTempC = nil
        sessionTrackPoints.removeAll(keepingCapacity: false)
    }

    private func appendTrackPointIfNeededLocked(
        timestamp: TimeInterval,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double,
        speedKmh: Double,
        powerWatts: Double?,
        cellDeltaMv: Int?
    ) {
        guard sessionTrackPoints.count < Self.maxTrackPointsPerSession else { return }
        guard TripGeoMath.isValidCoordinate(latitude: latitude, longitude: longitude) else { return }

        if let last = sessionTrackPoints.last {
            let dt = timestamp - last.timestamp
            if dt < 0 { return }
            let distMeters = TripGeoMath.haversineMeters(
                lat1: last.latitude,
                lon1: last.longitude,
                lat2: latitude,
                lon2: longitude
            )
            // Keep sample if >= 1 Hz OR moved >= 5 m
            guard dt >= Self.trackSampleIntervalSec || distMeters >= Self.trackSampleMinDisplacementMeters else {
                return
            }
        }

        let cleanPower = powerWatts.flatMap { $0.isFinite ? $0 : nil }
        sessionTrackPoints.append(
            TripTrackPoint(
                timestamp: timestamp,
                latitude: latitude,
                longitude: longitude,
                altitudeMeters: altitudeMeters.isFinite ? altitudeMeters : 0,
                speedKmh: speedKmh.isFinite ? max(0.0, speedKmh) : 0,
                powerWatts: cleanPower,
                cellDeltaMv: cellDeltaMv
            )
        )
    }

    private func resolvePowerWattsLocked(snapshot: TelemetrySnapshot) -> Double? {
        if _bmsConnected, let bmsPower = _bmsTelemetry?.dischargePowerWatts, bmsPower.isFinite {
            return bmsPower
        }
        if let vehiclePower = snapshot.vehiclePowerWatts, vehiclePower.isFinite {
            return vehiclePower
        }
        return nil
    }

    private func trimEnergyWindowLocked() {
        while energyWindow.count > 2,
              let oldest = energyWindow.first,
              let second = energyWindow.dropFirst().first,
              (sessionDistanceKm - second.cumKm) >= Self.maxWindowDistanceKm {
            _ = oldest
            energyWindow.removeFirst()
        }
    }

    private func computeEnergyMetricsLocked(snapshot: TelemetrySnapshot) -> CustomEnergyMetrics {
        let oldest = energyWindow.first ?? EnergyWindowSample(cumKm: 0, cumConsumedWh: 0, cumRegenWh: 0)
        let windowKm = max(0.0, sessionDistanceKm - oldest.cumKm)

        var whPerKm: Double? = nil
        if windowKm >= Self.minWindowDistanceKm {
            let deltaConsumed = max(0.0, consumedWh - oldest.cumConsumedWh)
            let deltaRegen = max(0.0, regenWh - oldest.cumRegenWh)
            let deltaNet = deltaConsumed - deltaRegen
            let rawWhPerKm: Double
            if deltaNet > 0.01 {
                rawWhPerKm = deltaNet / windowKm
            } else if deltaConsumed > 0.01 {
                rawWhPerKm = deltaConsumed / windowKm
            } else {
                rawWhPerKm = 0.0
            }
            if rawWhPerKm > 0 {
                whPerKm = min(Self.maxReasonableWhPerKm, max(Self.minReasonableWhPerKm, rawWhPerKm))
            }
        }

        var dynamicRangeKm: Double? = nil
        if let wh = whPerKm, wh > 0, let remWh = estimateRemainingWhLocked(snapshot: snapshot), remWh > 0 {
            dynamicRangeKm = min(Self.maxReasonableRangeKm, max(0.0, remWh / wh))
        }

        return CustomEnergyMetrics(
            whPerKm: whPerKm,
            dynamicRangeKm: dynamicRangeKm,
            consumedWh: consumedWh,
            regenWh: regenWh,
            sessionDistanceKm: sessionDistanceKm,
            windowDistanceKm: windowKm
        )
    }

    private func estimateRemainingWhLocked(snapshot: TelemetrySnapshot) -> Double? {
        let nominalV = resolveNominalVoltageLocked(snapshot: snapshot)

        // 1. Prefer direct BMS remainingCapacityAh * nominalV
        if _bmsConnected, let remAh = _bmsTelemetry?.remainingCapacityAh, remAh.isFinite, remAh > 0 {
            return remAh * nominalV
        }

        // 2. Fallback to SOC% * packWh (prefer BMS designCapacityAh, else configured fallback)
        let soc: Int? = (_bmsConnected ? _bmsTelemetry?.socPercent : nil) ?? snapshot.vehicleBatteryPercent
        guard let soc, soc >= 0, soc <= 100 else { return nil }

        let packWh: Double
        if _bmsConnected, let designAh = _bmsTelemetry?.designCapacityAh, designAh.isFinite, designAh > 1.0 {
            packWh = designAh * nominalV
        } else {
            packWh = max(100.0, _config.fallbackNominalPackWh)
        }
        return (Double(soc) / 100.0) * packWh
    }

    private func resolveNominalVoltageLocked(snapshot: TelemetrySnapshot) -> Double {
        if let nom = snapshot.batteryNominalVoltage, nom >= 24, nom <= 120 {
            return Double(nom)
        }
        let liveV = (_bmsConnected ? _bmsTelemetry?.packVoltageVolts : nil) ?? snapshot.vehicleBatteryVoltage
        if let v = liveV, v.isFinite, v >= 20.0 {
            switch v {
            case ..<54.0: return 48.0
            case ..<66.0: return 60.0
            case ..<82.0: return 72.0
            case ..<92.0: return 84.0
            default: return 96.0
            }
        }
        return 72.0
    }

    private func updateSessionBMSExtremesLocked(_ bms: BMSTelemetry) {
        if let delta = bms.deltaCellMillivolts, delta >= 0 {
            sessionMaxCellDeltaMv = sessionMaxCellDeltaMv.map { max($0, delta) } ?? delta
        }
        if let maxT = bms.temperaturesC.filter({ $0.isFinite && $0 > -40 && $0 < 150 }).max() {
            sessionMaxCellTempC = sessionMaxCellTempC.map { max($0, maxT) } ?? maxT
        }
        if let mosT = bms.mosfetTempC, mosT.isFinite, mosT > -40, mosT < 180 {
            sessionMaxMosTempC = sessionMaxMosTempC.map { max($0, mosT) } ?? mosT
        }
        if let p = bms.dischargePowerWatts, p.isFinite {
            if p > Self.powerDeadbandWatts {
                sessionPeakPowerW = max(sessionPeakPowerW, p)
            } else if p < -Self.powerDeadbandWatts {
                sessionPeakRegenW = max(sessionPeakRegenW, abs(p))
            }
        }
        if bms.peakPowerWatts.isFinite {
            sessionPeakPowerW = max(sessionPeakPowerW, bms.peakPowerWatts)
        }
        if bms.peakRegenWatts.isFinite {
            sessionPeakRegenW = max(sessionPeakRegenW, bms.peakRegenWatts)
        }
        if let cur = bms.currentAmps, cur.isFinite {
            // Convention: negative = discharging, positive = charging/regen
            if cur < 0 {
                sessionPeakDischargeCurrentA = max(sessionPeakDischargeCurrentA, abs(cur))
            } else if cur > 0 {
                sessionPeakChargeCurrentA = max(sessionPeakChargeCurrentA, cur)
            }
        }
    }

    private func archiveCurrentSessionLocked(at endTs: TimeInterval, reason: String) -> CustomTripArchiveSummary? {
        guard sessionDistanceKm >= _config.minimumArchiveDistanceKm else {
            return nil
        }
        let startTs = sessionStartedAt ?? endTs
        let duration = max(1.0, endTs - startTs)
        let avgSpeed = sessionDistanceKm / (duration / 3600.0)
        let netWh = max(0.0, consumedWh - regenWh)
        let avgWhPerKm: Double? = sessionDistanceKm >= 0.05 && netWh > 0
            ? min(Self.maxReasonableWhPerKm, max(Self.minReasonableWhPerKm, netWh / sessionDistanceKm))
            : nil

        return CustomTripArchiveSummary(
            startedAt: startTs,
            endedAt: endTs,
            distanceKm: sessionDistanceKm,
            durationSec: duration,
            maxSpeedKmh: sessionMaxSpeedKmh,
            avgSpeedKmh: avgSpeed,
            peakPowerWatts: sessionPeakPowerW,
            peakRegenWatts: sessionPeakRegenW,
            consumedWh: consumedWh,
            regenWh: regenWh,
            avgWhPerKm: avgWhPerKm,
            maxCellDeltaMv: sessionMaxCellDeltaMv,
            maxCellTempC: sessionMaxCellTempC,
            maxMosTempC: sessionMaxMosTempC,
            archiveReason: reason
        )
    }
}
