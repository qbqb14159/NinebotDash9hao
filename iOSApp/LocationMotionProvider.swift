// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

#if os(iOS)
import CoreLocation
import CoreMotion
import Foundation
import UIKit

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Collects vehicular GNSS speed/distance/heading/altitude fused with 50 Hz 6-axis
/// magnetometer-free horizontal IMU acceleration (`.xArbitraryZVertical`) via
/// `SpeedFusionEngine` (Smith Predictor delay compensation + ZUPT).
final class LocationMotionProvider: NSObject, CLLocationManagerDelegate {
    private let lock = NSLock()
    private let locationManager = CLLocationManager()
    private let motionManager = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let fusion = SpeedFusionEngine()
    private var altitudeFilter = AltitudeFusionFilter()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "NinebotDash.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()

    struct LiveGPSCoordinate: Sendable {
        let latitude: Double
        let longitude: Double
        let accuracyMeters: Double
        let courseDegrees: Double?
        let fixUptime: Double
        let sampleTimestampSec: TimeInterval
    }

    struct LatestGPSSampleMetadata: Sendable {
        let sampleTimestampSec: TimeInterval
        let receivedUptimeSec: TimeInterval
        let initialFixAgeSec: TimeInterval
        let speedKmh: Double?
        let horizontalAccuracyMeters: Double
        let speedAccuracyMps: Double?
        let hasValidFix: Bool

        func ageSeconds(atUptime nowUptime: TimeInterval) -> TimeInterval {
            max(0.0, initialFixAgeSec + max(0.0, nowUptime - receivedUptimeSec))
        }
    }

    private var maxSpeedKmh: Double = 0
    private var tripDistanceMeters: Double = 0
    private var tripStartedAt: Date?
    private var lastValidLocation: CLLocation?
    private var previousCallbackLocation: CLLocation?
    private var latestObservedSampleTimestampSec: TimeInterval?
    private var lastCourseAnchorLocation: CLLocation?
    private var latestValidCoordinate: LiveGPSCoordinate?
    private var latestGPSSample: LatestGPSSampleMetadata?
    private var recordingSpeedTime: TimeInterval?
    func recordingSpeedAge(atUptime now: TimeInterval) -> TimeInterval? {
        lock.withLock { latestGPSSample == nil ? nil : recordingSpeedTime.map { now - $0 } }
    }
    private var altitudeMeters: Double = 0
    private var hasValidAltitude: Bool = false
    private var altitudeSource: RideAltitudeSource = .unknown
    private var headingDegrees: Double = 0
    private var gpsAccuracyMeters: Double = -1
    private var hasGPSFix: Bool = false

    private var rawRollDeg: Double = 0
    private var rollZeroOffsetDeg: Double = 0
    private var smoothedLeanDeg: Double = 0
    private var maxLeftLeanDeg: Double = 0
    private var maxRightLeanDeg: Double = 0

    private var speedHistory: [Double] = []
    private var lastHistoryRecordedAt: TimeInterval = 0
    private var lastGPSDiagLogAt: TimeInterval = 0
    private var lastAccuracyDropLogUptime: TimeInterval = 0
    private var lastAcceptedSpeed: (timestamp: Date, kmh: Double)?
    private var pendingDelta: (origin: CLLocation, kmh: Double)?
    private var lastGPSReport: (uptime: TimeInterval, state: GPSReportState)?
    private var externalVehicleSpeedKmh: Double = 0
    private var externalVehicleSpeedUptime: TimeInterval = 0
    private var independentWheelSpeedKmh: Double = 0
    private var independentWheelSpeedUptime: TimeInterval = 0
    private var lastWatchdogRestartUptime: TimeInterval = -.infinity
    private var watchdogState = BackgroundGPSWatchdogState()

    private var loggedFirstIMUSample: Bool = false
    private var imuRateWindowStart: TimeInterval = 0
    private var imuRateWindowCount: Int = 0
    private var measuredIMUHZ: Double = 0

    // Main-thread-only lifecycle state
    private var isStarted: Bool = false
    private var isPausedForBackground: Bool = false
    private var backgroundLocationEnabled: Bool = false
    private var isNavigationActiveForWatchdog: Bool = false
    private var isLocationUpdating: Bool = false
    private var isMotionUpdating: Bool = false
    private var isAltimeterUpdating: Bool = false
    private var hasLoggedAuthReady: Bool = false
    private var hasLoggedMotionStart: Bool = false
    private var backgroundStallWatchdogTimer: DispatchSourceTimer?
    /// Strongly held `CLBackgroundActivitySession` on iOS 17+ while background location is enabled.
    /// Unverified hypothesis note: held as a mitigation against potential iOS background location
    /// suspension; does NOT guarantee cold-start background launch or uninterrupted GPS reception.
    private var backgroundActivitySession: AnyObject?

    var onLog: ((String) -> Void)?

    struct GPSContext {
        enum WiFi: String { case notDetected, ambiguous, dashboard }
        var dashboardWiFi: WiFi = .notDetected
        var streaming = false
        var streamReady = false
        var background = false
        var bleConnected = false
        var bleKmh: Double?
        var bleAgeSec: Double?

        // A raw wheel sample, never a GPS-derived watchdog value. Only compare nearly
        // simultaneous observations; a still-arbitrable six-second-old speed is too old.
        var freshBLE: Double? {
            guard bleConnected, let age = bleAgeSec, (0...1.5).contains(age),
                  let speed = bleKmh, speed.isFinite, speed >= 0 else { return nil }
            return speed
        }
    }

    var gpsContext: ((TimeInterval) -> GPSContext)?

    private struct GPSReportState: Equatable {
        let wifi: GPSContext.WiFi
        let streaming: Bool
        let ready: Bool
        let background: Bool
        let freshBLE: Bool
        let reason: String
        let source: String
    }

    var imuFusionEnabled: Bool {
        get { lock.withLock { fusion.fusionEnabled } }
        set { lock.withLock { fusion.fusionEnabled = newValue } }
    }

    var gpsInternalLagSeconds: Double {
        get { lock.withLock { fusion.gpsInternalLagSeconds } }
        set { lock.withLock { fusion.gpsInternalLagSeconds = newValue } }
    }

    var latestCoordinate: LiveGPSCoordinate? {
        lock.withLock { latestValidCoordinate }
    }

    /// Returns the latest GPS coordinate ONLY if GPS fix is currently valid and fresher than `maxAgeSec`.
    func freshCoordinate(
        atUptime nowUptime: TimeInterval,
        maxAgeSec: TimeInterval = 3.0
    ) -> (coord: LiveGPSCoordinate, sampleTimestampSec: TimeInterval?)? {
        lock.withLock {
            guard hasGPSFix, let coord = latestValidCoordinate else { return nil }
            let age = nowUptime - coord.fixUptime
            guard age.isFinite, age >= -1.0, age <= max(0.5, maxAgeSec) else { return nil }
            return (coord, coord.sampleTimestampSec)
        }
    }

    var latestGPSSampleMetadata: LatestGPSSampleMetadata? {
        lock.withLock { latestGPSSample }
    }

    override init() {
        super.init()
        locationManager.delegate = self
        // `.otherNavigation` + `BestForNavigation` retains Apple's high-frequency GNSS Doppler tracking
        // for two-wheelers while disabling `.automotiveNavigation`'s car-lane road-snapping that pulls
        // riders in non-motorized / left-side lanes onto motorized carriageways.
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .otherNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.pausesLocationUpdatesAutomatically = false
        // Keep background location OFF by default; only enabled while Ninebot projection is active.
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
    }

    func start() {
        performOnMain {
            self.isStarted = true
            let inBackground = UIApplication.shared.applicationState == .background
            self.isPausedForBackground = inBackground && !self.backgroundLocationEnabled

            let status = self.locationManager.authorizationStatus
            if status == .notDetermined {
                self.locationManager.requestWhenInUseAuthorization()
            }
            guard !self.isPausedForBackground else { return }
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.applyLocationTrackingState()
            }
            self.startMotionTrackingIfNeeded()
        }
    }

    /// Enables or disables background GPS updates and iOS's blue background-location indicator.
    /// Should only be enabled while Ninebot dashboard projection is running.
    func setBackgroundLocationEnabled(_ enabled: Bool) {
        performOnMain {
            let changed = self.backgroundLocationEnabled != enabled
            self.backgroundLocationEnabled = enabled

            if enabled {
                self.isPausedForBackground = false
                self.updateBackgroundActivitySessionOnMain(active: true)
                let status = self.locationManager.authorizationStatus
                if status == .notDetermined {
                    self.locationManager.requestWhenInUseAuthorization()
                } else if status == .authorizedWhenInUse {
                    self.locationManager.requestAlwaysAuthorization()
                }
                if status == .authorizedWhenInUse || status == .authorizedAlways {
                    self.applyLocationTrackingState()
                }
                if self.isStarted {
                    self.startMotionTrackingIfNeeded()
                    self.startAltimeterIfNeeded()
                }
                if changed {
                    self.onLog?("已开启后台定位（投屏/导航/连车骑行期间生效）")
                }
            } else {
                self.updateBackgroundActivitySessionOnMain(active: false)
                if !self.isNavigationActiveForWatchdog {
                    self.stopBackgroundStallWatchdog()
                }
                self.locationManager.allowsBackgroundLocationUpdates = false
                self.locationManager.showsBackgroundLocationIndicator = false
                if UIApplication.shared.applicationState == .background {
                    self.pauseForBackgroundOnMain()
                } else if changed {
                    self.onLog?("已关闭后台定位（仅前台活跃，退后台自动暂停）")
                }
            }
        }
    }

    func setNavigationActive(_ active: Bool) {
        performOnMain {
            let changed = self.isNavigationActiveForWatchdog != active
            self.isNavigationActiveForWatchdog = active
            if active && self.isLocationUpdating {
                if changed {
                    let now = ProcessInfo.processInfo.systemUptime
                    self.lock.withLock {
                        if self.watchdogState.lastNavUsableFixUptime <= 0 {
                            self.watchdogState.reset(at: now)
                        }
                    }
                }
                self.startBackgroundStallWatchdogIfNeeded()
            } else if !active && !self.backgroundLocationEnabled {
                self.stopBackgroundStallWatchdog()
            }
        }
    }

    func updateExternalVehicleSpeedKmh(
        _ speedKmh: Double?,
        atUptime uptime: TimeInterval,
        isIndependentWheelSpeed: Bool = false
    ) {
        lock.withLock {
            if let s = speedKmh, s.isFinite, s >= 0 {
                externalVehicleSpeedKmh = s
                externalVehicleSpeedUptime = uptime
                if isIndependentWheelSpeed {
                    independentWheelSpeedKmh = s
                    independentWheelSpeedUptime = uptime
                } else {
                    independentWheelSpeedKmh = 0
                    independentWheelSpeedUptime = 0
                }
            } else {
                externalVehicleSpeedKmh = 0
                externalVehicleSpeedUptime = 0
                independentWheelSpeedKmh = 0
                independentWheelSpeedUptime = 0
            }
        }
    }

    /// Pauses GPS, heading, and 50 Hz IMU when entering background without active projection,
    /// preserving trip totals while clearing transient filter state.
    func pauseForBackground() {
        performOnMain {
            self.pauseForBackgroundOnMain()
        }
    }

    /// Resumes foreground GPS, heading, and 50 Hz IMU when returning from an idle background pause.
    func resumeFromBackgroundIfNeeded() {
        performOnMain {
            guard self.isStarted, self.isPausedForBackground else { return }
            self.isPausedForBackground = false
            let status = self.locationManager.authorizationStatus
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.applyLocationTrackingState()
            }
            self.startMotionTrackingIfNeeded()
            self.startAltimeterIfNeeded()
            self.onLog?("回到前台，已恢复 GPS 与惯导采集")
        }
    }

    func stop() {
        performOnMain {
            self.isStarted = false
            self.backgroundLocationEnabled = false
            self.isPausedForBackground = false
            self.updateBackgroundActivitySessionOnMain(active: false)
            self.stopBackgroundStallWatchdog()
            self.stopAltimeterOnMain()
            self.locationManager.allowsBackgroundLocationUpdates = false
            self.locationManager.showsBackgroundLocationIndicator = false
            self.locationManager.stopUpdatingLocation()
            if CLLocationManager.headingAvailable() {
                self.locationManager.stopUpdatingHeading()
            }
            self.isLocationUpdating = false
            self.motionManager.stopDeviceMotionUpdates()
            self.isMotionUpdating = false
            self.lock.withLock {
                self.altitudeFilter.reset()
                self.altitudeMeters = 0
                self.hasValidAltitude = false
                self.altitudeSource = .unknown
            }
        }
    }

    func zeroLeanAngle() {
        lock.withLock {
            rollZeroOffsetDeg = rawRollDeg
            smoothedLeanDeg = 0
        }
        onLog?("压弯倾角已归零校准")
    }

    func resetTrip() {
        lock.withLock {
            maxSpeedKmh = 0
            tripDistanceMeters = 0
            tripStartedAt = Date()
            lastValidLocation = nil
            previousCallbackLocation = nil
            latestObservedSampleTimestampSec = nil
            lastAcceptedSpeed = nil
            pendingDelta = nil
            lastCourseAnchorLocation = nil
            maxLeftLeanDeg = 0
            maxRightLeanDeg = 0
            speedHistory.removeAll()
            altitudeFilter.reset()
            altitudeMeters = 0
            hasValidAltitude = false
            altitudeSource = .unknown
        }
        onLog?("本次骑行里程与极速记录已清零")
    }

    func controllerLeadDiagnostics(
        windowSec: TimeInterval,
        nowUptime: TimeInterval
    ) -> (imuDeltaKmh: Double, rawGpsSpeedKmh: Double, forwardAccelMps2: Double) {
        lock.withLock {
            let delta = fusion.recentForwardDeltaKmh(windowSec: windowSec, nowUptime: nowUptime)
            let gps = fusion.latestRawGpsSpeedKmh
            let aFwd = fusion.forwardG * 9.80665
            return (delta, gps, aFwd)
        }
    }

    func currentSnapshot(
        dashboardConnected: Bool,
        maxScaleKmh: Double,
        batteryLevel: Double,
        isCharging: Bool
    ) -> TelemetrySnapshot {
        return lock.withLock {
            let now = Date()
            let duration = tripStartedAt.map { now.timeIntervalSince($0) } ?? 0
            let tripKm = tripDistanceMeters / 1000.0
            let avgKmh = duration >= 5 ? (tripKm / (duration / 3600.0)) : 0
            fusion.expireGPSOnlySpeed(atUptime: ProcessInfo.processInfo.systemUptime)
            let currentSpeed = fusion.speedKmh
            if currentSpeed > maxSpeedKmh {
                maxSpeedKmh = currentSpeed
            }

            return TelemetrySnapshot(
                speedKmh: currentSpeed,
                maxSpeedKmh: maxSpeedKmh,
                avgSpeedKmh: avgKmh,
                tripDistanceKm: tripKm,
                tripDurationSec: duration,
                altitudeMeters: hasValidAltitude ? altitudeMeters : 0,
                hasValidAltitude: hasValidAltitude,
                altitudeSource: altitudeSource,
                headingDegrees: headingDegrees,
                gpsAccuracyMeters: gpsAccuracyMeters,
                hasGPSFix: hasGPSFix,
                leanAngleDeg: smoothedLeanDeg,
                maxLeftLeanDeg: maxLeftLeanDeg,
                maxRightLeanDeg: maxRightLeanDeg,
                longitudinalG: fusion.forwardG,
                batteryLevel: batteryLevel,
                isCharging: isCharging,
                speedHistory: speedHistory,
                timestamp: now,
                isSimulated: false,
                dashboardConnected: dashboardConnected,
                maxScaleKmh: maxScaleKmh
            )
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            if isStarted && (!isPausedForBackground || backgroundLocationEnabled) {
                isPausedForBackground = false
                applyLocationTrackingState()
            }
            if !hasLoggedAuthReady {
                hasLoggedAuthReady = true
                onLog?("GPS 定位权限已就绪（骑行高精度定位 + 50Hz Smith Predictor 延迟补偿）")
            }
        } else if status == .denied || status == .restricted {
            hasLoggedAuthReady = false
            onLog?("未获得定位权限，请在系统设置中开启位置权限以读取 GPS 速度")
        }
    }

    private struct SpeedDecision {
        var mps: Double?
        var accuracy: Double = -1
        var source = "none"
        var reason = "ok"
    }

    // Keep speed validation independent from the coordinate sent to the recorder.
    // Called with lock held. Never anchor continuity to a rejected speed.
    private func selectSpeed(
        _ loc: CLLocation, age: Double, dt: Double?, distance: Double?, context: GPSContext
    ) -> SpeedDecision {
        let pending = pendingDelta
        pendingDelta = nil
        guard (-1...3).contains(age) else { return .init(reason: "fix_age") }
        if let dt, dt <= 0 { return .init(reason: "time_order") }
        let ceiling = OdometerCalibrationConstants.maxPlausibleGpsSpeedKmh
        let wheel = context.freshBLE
        func implausible(_ kmh: Double) -> Bool {
            guard kmh.isFinite, kmh <= ceiling else { return true }
            // Allow Hall scaling, short sampling skew and braking. A disconnected or stale
            // wheel must never veto an otherwise plausible GNSS observation.
            if let wheel, abs(kmh - wheel) > max(20, wheel * 0.45) + 18 * abs(age - (context.bleAgeSec ?? 0)) {
                return true
            }
            if let last = lastAcceptedSpeed {
                let elapsed = loc.timestamp.timeIntervalSince(last.timestamp)
                if (0...3).contains(elapsed), kmh - last.kmh > 8 + 18 * elapsed {
                    return true
                }
            }
            return false
        }

        var result = SpeedDecision()
        if !loc.speed.isFinite || loc.speed >= 0 {
            guard loc.speed.isFinite, !implausible(loc.speed * 3.6) else {
                return .init(reason: "system_speed")
            }
            guard loc.speedAccuracy.isFinite, loc.speedAccuracy <= 5 else {
                return .init(reason: "speed_accuracy")
            }
            result = .init(mps: loc.speed, accuracy: loc.speedAccuracy, source: "system")
        }
        guard let dt, let distance, let prev = lastValidLocation else {
            return result.mps == nil ? .init(reason: "no_anchor") : result
        }
        guard dt <= 3 else {
            result.reason = "gap"
            return result
        }
        let deltaKmh = distance / dt * 3.6
        let jump = !deltaKmh.isFinite || deltaKmh > ceiling
            || (dt >= 0.4 && distance >= 5 && (implausible(deltaKmh)
                || result.mps.map { abs(deltaKmh - $0 * 3.6) > 25 } == true))
        if jump {
            // A bad coordinate does not by itself invalidate an independent system speed.
            result.reason = "position_jump"
            return result
        }
        if result.mps != nil { return result }
        let acc = max(loc.horizontalAccuracy, prev.horizontalAccuracy)
        guard dt >= 0.4, acc <= 35, distance <= 90 else { return .init(reason: "delta_quality") }
        if distance < 1.2, acc <= 20, (wheel ?? 0) < 5 {
            return .init(mps: 0, accuracy: 1.5, source: "delta_zero")
        }
        guard distance >= 2, !implausible(deltaKmh) else { return .init(reason: "delta_rejected") }
        // Without any contemporaneous reference, don't turn a single noisy displacement
        // into a high-speed start. A later system speed can always reacquire immediately.
        let recent = lastAcceptedSpeed.map { loc.timestamp.timeIntervalSince($0.timestamp) <= 3 } ?? false
        if wheel == nil, !recent, deltaKmh > 30 {
            // Confirm on a second leg with similar speed and net forward progress.
            // A jump followed by a snap-back has similar leg lengths but little net motion.
            guard let pending, abs(pending.kmh - deltaKmh) <= 15,
                  loc.distance(from: pending.origin) > max(distance, prev.distance(from: pending.origin)) else {
                pendingDelta = (prev, deltaKmh)
                return .init(reason: "delta_unconfirmed")
            }
        }
        return .init(mps: distance / dt, accuracy: max(3, acc / 5), source: "delta")
    }

    private func reportGPS(
        context: GPSContext, uptime: Double, age: Double, dt: Double?, distance: Double?,
        accuracy: Double, systemMps: Double, speedAccuracy: Double, decision: SpeedDecision, fusedKmh: Double
    ) {
        let state = GPSReportState(
            wifi: context.dashboardWiFi, streaming: context.streaming, ready: context.streamReady,
            background: context.background, freshBLE: context.freshBLE != nil,
            reason: decision.reason, source: decision.source
        )
        let abnormal = decision.reason != "ok"
        if let last = lastGPSReport, last.state == state, uptime - last.uptime < (abnormal ? 1 : 10) { return }
        lastGPSReport = (uptime, state)
        func number(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "-" }
            return String(format: "%.2f", value)
        }
        let deltaKmh: Double? = dt.flatMap { interval in
            interval > 0 ? distance.map { $0 / interval * 3.6 } : nil
        }
        // Explicit allowlist even when the user disables export-time redaction.
        let fields = [
            "dashWiFi": state.wifi.rawValue, "streaming": String(state.streaming),
            "streamReady": String(state.ready), "background": String(state.background),
            "dtSec": number(dt), "ageSec": number(age), "accuracyM": number(accuracy),
            "stepM": number(distance), "deltaKmh": number(deltaKmh),
            "systemKmh": number(systemMps >= 0 ? systemMps * 3.6 : nil),
            "speedAccuracyMps": number(speedAccuracy), "source": decision.source,
            "acceptedKmh": number(decision.mps.map { $0 * 3.6 }), "fusedKmh": number(fusedKmh),
            "bleConnected": String(context.bleConnected), "bleKmh": number(context.bleKmh),
            "bleAgeSec": number(context.bleAgeSec), "bleFresh": String(state.freshBLE),
            "reason": decision.reason, "action": decision.mps == nil ? "skip_speed" : "fuse"
        ]
        _ = CustomDiagnosticLogStore.shared.log(
            level: abnormal ? .warn : .info, module: .gps, event: abnormal ? "gps_anomaly" : "gps_sample",
            message: "GPS \(decision.reason) / \(decision.source)", kv: fields
        )
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !isPausedForBackground || backgroundLocationEnabled else { return }
        guard let loc = locations.last else { return }
        let acc = loc.horizontalAccuracy
        let validFix = acc >= 0 && acc <= 65 && CLLocationCoordinate2DIsValid(loc.coordinate)
        let uptime = ProcessInfo.processInfo.systemUptime
        let age = Date().timeIntervalSince(loc.timestamp)
        let fixAge = max(0, age)
        let context = gpsContext?(uptime) ?? GPSContext()
        var dt: Double?
        var distance: Double?
        var decision = SpeedDecision(reason: "invalid_fix")
        var reportedFusedKmh = 0.0

        var diagLog: String?
        var recoveryLog: String?

        lock.withLock {
            let sampleTs = loc.timestamp.timeIntervalSince1970
            let coordValid = CLLocationCoordinate2DIsValid(loc.coordinate)
                && !(abs(loc.coordinate.latitude) < 1e-6 && abs(loc.coordinate.longitude) < 1e-6)
            let hasValidSystemSpeed = loc.speed.isFinite
                && loc.speed >= 1.5
                && loc.speedAccuracy.isFinite
                && loc.speedAccuracy >= 0.0
                && loc.speedAccuracy <= 5.0
            recoveryLog = watchdogState.recordLocationCallback(
                receivedAt: uptime,
                accuracyMeters: acc,
                fixAgeSeconds: age,
                sampleTimestampSec: sampleTs,
                latitude: coordValid ? loc.coordinate.latitude : nil,
                longitude: coordValid ? loc.coordinate.longitude : nil,
                isCoordinateValid: coordValid,
                hasValidSystemSpeed: hasValidSystemSpeed,
                consumeRecoveryLog: true
            )
            // Keep both legs of a jump observable even if the first leg broke speed continuity.
            dt = previousCallbackLocation.map { loc.timestamp.timeIntervalSince($0.timestamp) }
            if CLLocationCoordinate2DIsValid(loc.coordinate), let prev = previousCallbackLocation,
               CLLocationCoordinate2DIsValid(prev.coordinate) {
                distance = loc.distance(from: prev)
            }
            let sameAnchor = lastValidLocation === previousCallbackLocation
            let isOutOfOrderSample = latestObservedSampleTimestampSec.map { sampleTs <= $0 } ?? false
            let isFreshAgeForState = age.isFinite && (-1.0...5.0).contains(age)
            let estimatedSampleUptime = uptime - max(0.0, age)
            let isPreRestartCache = lastWatchdogRestartUptime.isFinite
                && estimatedSampleUptime < (lastWatchdogRestartUptime - 0.05)
            // Do not let out-of-order, stale, or pre-restart cached callbacks overwrite/clear fresher state.
            if isOutOfOrderSample || !isFreshAgeForState || isPreRestartCache {
                decision = SpeedDecision(reason: isOutOfOrderSample ? "time_order" : "fix_age")
                reportedFusedKmh = fusion.speedKmh
                return
            }
            latestObservedSampleTimestampSec = sampleTs
            previousCallbackLocation = loc
            fusion.expireGPSOnlySpeed(atUptime: uptime)
            reportedFusedKmh = fusion.speedKmh
            gpsAccuracyMeters = acc
            hasGPSFix = validFix
            guard validFix else {
                latestValidCoordinate = nil
                latestGPSSample = nil
                lastValidLocation = nil
                pendingDelta = nil
                lastCourseAnchorLocation = nil
                let altOut = altitudeFilter.markGPSInvalid(at: uptime)
                altitudeMeters = altOut.isValid ? altOut.altitudeMeters : 0
                hasValidAltitude = altOut.isValid
                altitudeSource = altOut.source
                if uptime - lastAccuracyDropLogUptime >= 10.0 {
                    lastAccuracyDropLogUptime = uptime
                    diagLog = String(
                        format: "丢弃低精度定位：acc=%.1fm fixAge=%.1fs",
                        acc,
                        fixAge
                    )
                }
                return
            }

            if tripStartedAt == nil {
                tripStartedAt = loc.timestamp
            }

            let window = lastValidLocation.map { loc.timestamp.timeIntervalSince($0.timestamp) }
            let travel = sameAnchor ? distance : lastValidLocation.map { loc.distance(from: $0) }
            if let dt, dt > 0, let window, window > 0, let travel,
               loc.speed < 0, acc <= 35, (-1...3).contains(age),
               window < 0.4 || (window < 0.95 && travel < 2),
               travel / window * 3.6 <= OdometerCalibrationConstants.maxPlausibleGpsSpeedKmh {
                decision = SpeedDecision(reason: "delta_wait")
            } else {
                decision = selectSpeed(
                    loc, age: age, dt: dt.flatMap { $0 <= 0 ? $0 : window }, distance: travel, context: context
                )
                recordingSpeedTime = decision.mps == nil ? nil : uptime - fixAge
            }
            let measuredSpeedMps = decision.mps
            let effectiveSpeedAccuracyMps = decision.accuracy
            if let speedMps = measuredSpeedMps {
                lastAcceptedSpeed = (loc.timestamp, speedMps * 3.6)
                let courseDeg: Double? = loc.course >= 0 ? loc.course : nil
                fusion.ingestGPSSpeed(
                    gpsSpeedMps: speedMps,
                    speedAccuracyMps: effectiveSpeedAccuracyMps,
                    fixAgeSeconds: fixAge,
                    uptime: uptime,
                    courseDegrees: courseDeg,
                    courseAccuracyDeg: loc.courseAccuracy
                )
            }

            latestGPSSample = LatestGPSSampleMetadata(
                sampleTimestampSec: loc.timestamp.timeIntervalSince1970,
                receivedUptimeSec: uptime,
                initialFixAgeSec: fixAge,
                speedKmh: measuredSpeedMps.map { $0 * 3.6 },
                horizontalAccuracyMeters: acc,
                speedAccuracyMps: effectiveSpeedAccuracyMps >= 0 ? effectiveSpeedAccuracyMps : nil,
                hasValidFix: validFix
            )

            let fusedKmh = fusion.speedKmh
            reportedFusedKmh = fusedKmh
            maxSpeedKmh = max(maxSpeedKmh, fusedKmh)

            let altOut = altitudeFilter.ingestGPS(
                altitudeMeters: loc.altitude,
                verticalAccuracyMeters: loc.verticalAccuracy,
                timestamp: uptime
            )
            altitudeMeters = altOut.isValid ? altOut.altitudeMeters : 0
            hasValidAltitude = altOut.isValid
            altitudeSource = altOut.source

            // Only emit a movement course when GNSS reports a valid, accurate heading while actually moving,
            // falling back to verified displacement bearing (>= 4.5 m) so stale standstill courses never skew the map.
            let gnssSpeedMps = measuredSpeedMps ?? 0.0
            let courseAccOk = loc.courseAccuracy >= 0.0 && loc.courseAccuracy <= 45.0
            var reliableCourseDeg: Double?
            if loc.course >= 0.0 && courseAccOk && gnssSpeedMps >= 1.2 {
                reliableCourseDeg = loc.course
                if acc <= 25.0 {
                    lastCourseAnchorLocation = loc
                }
            } else if acc <= 25.0 {
                if let anchor = lastCourseAnchorLocation {
                    let dt = loc.timestamp.timeIntervalSince(anchor.timestamp)
                    if dt < 0.0 || dt > 6.0 {
                        lastCourseAnchorLocation = loc
                    } else if dt >= 0.4 {
                        let disp = loc.distance(from: anchor)
                        if disp >= 4.5 && (disp / dt) >= 1.2 {
                            reliableCourseDeg = GeoCoordMath.initialBearingDeg(
                                from: NavigationGeoPoint(latitude: anchor.coordinate.latitude, longitude: anchor.coordinate.longitude),
                                to: NavigationGeoPoint(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
                            )
                            lastCourseAnchorLocation = loc
                        }
                    }
                } else {
                    lastCourseAnchorLocation = loc
                }
            }
            if let reliableCourseDeg {
                headingDegrees = reliableCourseDeg
            }

            // Keep the speed anchor across short intervals; diagnostic steps remain per callback.
            switch decision.reason {
            case "delta_wait":
                break
            case "fix_age", "time_order", "position_jump", "system_speed", "speed_accuracy":
                lastValidLocation = nil
            default:
                if decision.reason == "ok", let travel, acc <= 35, travel >= 1.2, travel <= 120,
                   let window, window > 0, window <= 3,
                   travel / window * 3.6 <= OdometerCalibrationConstants.maxPlausibleGpsSpeedKmh {
                    tripDistanceMeters += travel
                }
                lastValidLocation = loc
            }
            if decision.reason != "fix_age" && decision.reason != "time_order" {
                latestValidCoordinate = LiveGPSCoordinate(
                    latitude: loc.coordinate.latitude,
                    longitude: loc.coordinate.longitude,
                    accuracyMeters: acc,
                    courseDegrees: reliableCourseDeg,
                    fixUptime: max(0.0, uptime - max(0.0, fixAge)),
                    sampleTimestampSec: sampleTs
                )
            }

            if uptime - lastHistoryRecordedAt >= 0.4 || speedHistory.isEmpty {
                lastHistoryRecordedAt = uptime
                speedHistory.append(fusedKmh)
                if speedHistory.count > 60 {
                    speedHistory.removeFirst(speedHistory.count - 60)
                }
            }

            let diag = fusion.diagnostics
            let isActiveMotion = fusedKmh >= 1.5 || (measuredSpeedMps ?? 0) >= 0.5 || abs(diag.lastForwardAccelMps2) >= 0.6
            if uptime - lastGPSDiagLogAt >= 2.0 && isActiveMotion {
                lastGPSDiagLogAt = uptime
                let rawText = measuredSpeedMps.map { String(format: "%.1f", $0 * 3.6) } ?? "--"
                let curText = String(format: "%.1f", measuredSpeedMps != nil ? diag.preFusionKmh : fusedKmh)
                let targetText = measuredSpeedMps != nil ? String(format: "%.1f", diag.targetKmh) : "--"
                let deltaText = measuredSpeedMps != nil ? String(format: "%+.1f", diag.imuDeltaKmhOverTau) : "--"
                let zuptTag = diag.isStationaryLocked ? " · ZUPT锁0" : ""
                diagLog = String(
                    format: "GPS 采样：原始=%@ | 当前=%@ -> 目标=%@ km/h (ΔIMU=%@, τ=%.1fs) | IMU=%.0fHz aFwd=%+.2fm/s² | 精度=±%.0fm 延迟=%.0fms%@",
                    rawText,
                    curText,
                    targetText,
                    deltaText,
                    diag.effectiveLagSec,
                    measuredIMUHZ,
                    diag.lastForwardAccelMps2,
                    acc,
                    fixAge * 1000.0,
                    zuptTag
                )
            }
        }

        reportGPS(
            context: context, uptime: uptime, age: age, dt: dt, distance: distance,
            accuracy: acc, systemMps: loc.speed, speedAccuracy: loc.speedAccuracy,
            decision: decision, fusedKmh: reportedFusedKmh
        )
        if let recoveryLog {
            onLog?(recoveryLog)
        }
        if let diagLog {
            onLog?(diagLog)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard !isPausedForBackground || backgroundLocationEnabled else { return }
        guard newHeading.headingAccuracy >= 0 && newHeading.headingAccuracy <= 35.0 else { return }
        let deg = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        lock.withLock {
            if fusion.speedKmh < 4.0 {
                headingDegrees = deg
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onLog?("定位回调提示：\(error.localizedDescription)")
    }

    // MARK: - Private

    private func performOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    private func pauseForBackgroundOnMain() {
        guard !backgroundLocationEnabled else { return }
        let wasActive = isLocationUpdating || isMotionUpdating || isAltimeterUpdating || !isPausedForBackground
        isPausedForBackground = true
        updateBackgroundActivitySessionOnMain(active: false)
        stopBackgroundStallWatchdog()
        stopAltimeterOnMain()
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
        if isLocationUpdating {
            locationManager.stopUpdatingLocation()
            if CLLocationManager.headingAvailable() {
                locationManager.stopUpdatingHeading()
            }
            isLocationUpdating = false
        }
        if isMotionUpdating {
            motionManager.stopDeviceMotionUpdates()
            isMotionUpdating = false
        }
        lock.withLock {
            hasGPSFix = false
            latestValidCoordinate = nil
            latestGPSSample = nil
            lastValidLocation = nil
            previousCallbackLocation = nil
            latestObservedSampleTimestampSec = nil
            lastAcceptedSpeed = nil
            pendingDelta = nil
            lastCourseAnchorLocation = nil
            imuRateWindowStart = 0
            imuRateWindowCount = 0
            measuredIMUHZ = 0
            fusion.reset()
            altitudeFilter.reset()
            altitudeMeters = 0
            hasValidAltitude = false
            altitudeSource = .unknown
        }
        if wasActive {
            onLog?("未开启投屏/导航/连车骑行，退入后台已暂停 GPS、气压计与惯导采集")
        }
    }

    private func updateBackgroundActivitySessionOnMain(active: Bool) {
        if #available(iOS 17.0, *) {
            if active {
                if backgroundActivitySession == nil {
                    backgroundActivitySession = CLBackgroundActivitySession()
                    onLog?("已启动后台定位会话（iOS 17+，CLBackgroundActivitySession）")
                }
            } else if let session = backgroundActivitySession as? CLBackgroundActivitySession {
                session.invalidate()
                backgroundActivitySession = nil
                onLog?("已释放 CLBackgroundActivitySession")
            }
        }
    }

    private func startAltimeterIfNeeded() {
        guard !isAltimeterUpdating else { return }
        guard CMAltimeter.isRelativeAltitudeAvailable() else { return }
        isAltimeterUpdating = true
        altimeter.startRelativeAltitudeUpdates(to: motionQueue) { [weak self] data, error in
            guard let self else { return }
            let uptime = ProcessInfo.processInfo.systemUptime
            if error != nil {
                self.lock.withLock {
                    let altOut = self.altitudeFilter.markBarometerUnavailable(at: uptime)
                    self.altitudeMeters = altOut.isValid ? altOut.altitudeMeters : 0
                    self.hasValidAltitude = altOut.isValid
                    self.altitudeSource = altOut.source
                }
                return
            }
            guard let rel = data?.relativeAltitude.doubleValue, rel.isFinite else { return }
            self.lock.withLock {
                let altOut = self.altitudeFilter.ingestBarometer(
                    relativeAltitudeMeters: rel,
                    timestamp: uptime
                )
                self.altitudeMeters = altOut.isValid ? altOut.altitudeMeters : 0
                self.hasValidAltitude = altOut.isValid
                self.altitudeSource = altOut.source
            }
        }
    }

    private func stopAltimeterOnMain() {
        guard isAltimeterUpdating else { return }
        altimeter.stopRelativeAltitudeUpdates()
        isAltimeterUpdating = false
        let uptime = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            let altOut = altitudeFilter.markBarometerUnavailable(at: uptime)
            altitudeMeters = altOut.isValid ? altOut.altitudeMeters : 0
            hasValidAltitude = altOut.isValid
            altitudeSource = altOut.source
        }
    }

    private func applyLocationTrackingState() {
        locationManager.allowsBackgroundLocationUpdates = backgroundLocationEnabled
        locationManager.showsBackgroundLocationIndicator = backgroundLocationEnabled
        updateBackgroundActivitySessionOnMain(active: backgroundLocationEnabled)
        if !isLocationUpdating {
            locationManager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() {
                locationManager.startUpdatingHeading()
            }
            isLocationUpdating = true
            let now = ProcessInfo.processInfo.systemUptime
            lock.withLock {
                watchdogState.reset(at: now)
            }
        }
        startAltimeterIfNeeded()
        if (backgroundLocationEnabled || isNavigationActiveForWatchdog) && isLocationUpdating {
            startBackgroundStallWatchdogIfNeeded()
        } else {
            stopBackgroundStallWatchdog()
        }
    }

    private func startBackgroundStallWatchdogIfNeeded() {
        guard backgroundStallWatchdogTimer == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            if watchdogState.lastSystemCallbackUptime <= 0 {
                watchdogState.reset(at: now)
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 3.0, repeating: 3.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            self?.checkBackgroundLocationStallOnMain()
        }
        backgroundStallWatchdogTimer = timer
        timer.resume()
    }

    private func stopBackgroundStallWatchdog() {
        backgroundStallWatchdogTimer?.cancel()
        backgroundStallWatchdogTimer = nil
    }

    private func checkBackgroundLocationStallOnMain() {
        guard (backgroundLocationEnabled || isNavigationActiveForWatchdog), isLocationUpdating else {
            stopBackgroundStallWatchdog()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let bgEnabled = backgroundLocationEnabled
        let navActive = isNavigationActiveForWatchdog
        let decision: BackgroundGPSWatchdogDecision = lock.withLock {
            let extMoving = externalVehicleSpeedUptime > 0
                && (now - externalVehicleSpeedUptime) <= 3.0
                && externalVehicleSpeedKmh >= 3.0
            let wheelKmh: Double? = (independentWheelSpeedUptime > 0 && (now - independentWheelSpeedUptime) <= 3.0)
                ? independentWheelSpeedKmh
                : nil
            let gpsFresh = hasGPSFix
                && (latestGPSSample.map { $0.ageSeconds(atUptime: now) <= 3.0 } ?? false)
            let gpsMoving = gpsFresh && fusion.speedKmh >= 3.0
            let isMoving = extMoving || gpsMoving
            return watchdogState.evaluate(
                at: now,
                backgroundLocationEnabled: bgEnabled,
                isLocationUpdating: true,
                isNavigationActive: navActive,
                isVehicleMoving: isMoving,
                independentWheelSpeedKmh: wheelKmh
            )
        }

        if let log = decision.diagnosticLog {
            onLog?(log)
        }
        if decision.shouldRestartLocation {
            lock.withLock {
                lastWatchdogRestartUptime = now
            }
            locationManager.stopUpdatingLocation()
            locationManager.allowsBackgroundLocationUpdates = bgEnabled
            locationManager.showsBackgroundLocationIndicator = bgEnabled
            locationManager.pausesLocationUpdatesAutomatically = false
            locationManager.startUpdatingLocation()
        }
    }

    private func startMotionTrackingIfNeeded() {
        guard !isMotionUpdating else { return }
        guard motionManager.isDeviceMotionAvailable else {
            if !hasLoggedMotionStart {
                hasLoggedMotionStart = true
                onLog?("设备不支持 CoreMotion 惯导，将退化为纯 GPS 测速")
            }
            return
        }

        // Use 6-axis `.xArbitraryZVertical` (gyro + accel, NO magnetometer):
        // - Zero compass calibration stalls near electric scooter motors & batteries
        // - Instant rock-solid 50 Hz callbacks in any phone mount/pocket orientation
        let frame: CMAttitudeReferenceFrame = .xArbitraryZVertical
        motionManager.deviceMotionUpdateInterval = 1.0 / 50.0
        isMotionUpdating = true
        if !hasLoggedMotionStart {
            hasLoggedMotionStart = true
            onLog?("50Hz 六轴惯导已启动（.xArbitraryZVertical，免电机磁干扰）")
        }

        motionManager.startDeviceMotionUpdates(using: frame, to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let uptime = ProcessInfo.processInfo.systemUptime
            let rollDeg = motion.attitude.roll * 180.0 / .pi
            let rotMag = sqrt(
                motion.rotationRate.x * motion.rotationRate.x
                    + motion.rotationRate.y * motion.rotationRate.y
                    + motion.rotationRate.z * motion.rotationRate.z
            )

            // Convert CoreMotion userAcceleration -> physical acceleration in m/s²
            let axDev = -motion.userAcceleration.x * 9.80665
            let ayDev = -motion.userAcceleration.y * 9.80665
            let azDev = -motion.userAcceleration.z * 9.80665

            // Rotate device -> horizontal world plane using rotationMatrix, self-verified against gravity == (0,0,-1)
            let m = motion.attitude.rotationMatrix
            let g = motion.gravity
            let gzTranspose = m.m13 * g.x + m.m23 * g.y + m.m33 * g.z
            let gzDirect = m.m31 * g.x + m.m32 * g.y + m.m33 * g.z
            let useTranspose = abs(gzTranspose + 1.0) <= abs(gzDirect + 1.0)

            let worldX: Double
            let worldY: Double
            if useTranspose {
                worldX = m.m11 * axDev + m.m21 * ayDev + m.m31 * azDev
                worldY = m.m12 * axDev + m.m22 * ayDev + m.m32 * azDev
            } else {
                worldX = m.m11 * axDev + m.m12 * ayDev + m.m13 * azDev
                worldY = m.m21 * axDev + m.m22 * ayDev + m.m23 * azDev
            }

            var firstSampleLog: String?

            self.lock.withLock {
                if !self.loggedFirstIMUSample {
                    self.loggedFirstIMUSample = true
                    self.imuRateWindowStart = uptime
                    self.imuRateWindowCount = 0
                    firstSampleLog = "50Hz 惯导传感器首帧就绪（延迟补偿 τ=\(String(format: "%.1fs", self.fusion.gpsInternalLagSeconds))）"
                } else if self.imuRateWindowStart == 0 {
                    self.imuRateWindowStart = uptime
                    self.imuRateWindowCount = 0
                } else {
                    self.imuRateWindowCount += 1
                    let elapsed = uptime - self.imuRateWindowStart
                    if elapsed >= 2.0 {
                        self.measuredIMUHZ = Double(self.imuRateWindowCount) / elapsed
                        self.imuRateWindowStart = uptime
                        self.imuRateWindowCount = 0
                    }
                }

                self.rawRollDeg = rollDeg
                let relative = min(max(rollDeg - self.rollZeroOffsetDeg, -65), 65)
                self.smoothedLeanDeg = self.smoothedLeanDeg * 0.65 + relative * 0.35

                self.fusion.ingestHorizontalWorldAccel(
                    axMps2: worldX,
                    ayMps2: worldY,
                    rotationRateMag: rotMag,
                    uptime: uptime
                )

                // Record peak lean angles only while smoothly riding (>= 8 km/h and not being picked up/shaken)
                if self.fusion.speedKmh >= 8.0 && rotMag < 2.8 {
                    if self.smoothedLeanDeg < 0 {
                        self.maxLeftLeanDeg = max(self.maxLeftLeanDeg, -self.smoothedLeanDeg)
                    } else {
                        self.maxRightLeanDeg = max(self.maxRightLeanDeg, self.smoothedLeanDeg)
                    }
                }
            }

            if let firstSampleLog {
                self.onLog?(firstSampleLog)
            }
        }
    }
}
#endif
