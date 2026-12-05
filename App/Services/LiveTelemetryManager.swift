import CoreLocation
import CoreMotion
import Foundation
import NavHUDCore
import UIKit

/// 实时定位（CoreLocation 车载高敏模式）+ 50Hz 六轴无磁力计惯导（CoreMotion `.xArbitraryZVertical`）采集服务：
/// - 彻底免疫电动车电机/电池强磁干扰，且通过 gravity=(0,0,-1) 自校验旋转矩阵方向
/// - 50Hz IMU 融合全程在后台 `motionQueue` 完成，零主线程开销
/// - 支持非投屏退后台自动省电休眠（仅在投屏开启期间拉起后台定位与蓝条）
final class LiveTelemetryManager: NSObject, @unchecked Sendable {
    struct DiagnosticInfo: Sendable {
        var locationAuthStatus: String
        var gpsLocked: Bool
        var horizontalAccuracy: Double?
        var speedAccuracy: Double?
        var imuActive: Bool
        var imuForwardBiasG: Double
        var isStationaryLocked: Bool
        var bumpIntensity: Double
        var effectiveLagSec: Double
        var imuDeltaKmhOverTau: Double
    }

    struct RawGPSSpeedFix: Sendable {
        let speedKmh: Double
        let uptime: TimeInterval
        let horizontalAccuracy: Double?
        let speedAccuracy: Double?
        let fixAgeSeconds: TimeInterval
    }

    var onGPSLocationUpdate: ((GeoCoordinate, Double, Double?, Double?) -> Void)?
    var onDiagnosticEvent: ((DiagnosticLevel, String, String, [String: String]) -> Void)?

    private let lock = NSLock()
    private let fusion = TelemetryFusionEngine()
    private var latestSnapshot = TelemetrySnapshot()
    private var latestHorizontalAccuracy: Double?
    private var latestSpeedAccuracy: Double?
    private var latestRawGPSFixStorage: RawGPSSpeedFix?
    private var lastValidLocation: CLLocation?
    private var isRunning = false
    private var imuRunning = false
    private var isPausedForBackground = false
    private var backgroundLocationEnabled = false

    private let locationManager = CLLocationManager()
    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.ninebotfighterhud.imu"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()

    override init() {
        super.init()
        locationManager.delegate = self
        // `.automotiveNavigation` + `BestForNavigation` 开启苹果车载高敏多普勒测速模式
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
    }

    func updateFusionConfig(lagPreset: GPSLagPreset, bumpFilter: BumpFilterLevel) {
        lock.lock()
        fusion.gpsInternalLagSeconds = lagPreset.lagSeconds
        fusion.bumpFilterLevel = bumpFilter
        lock.unlock()
    }

    func currentSnapshot() -> TelemetrySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return latestSnapshot
    }

    /// 返回最近一次原生 CoreLocation 多普勒 GPS 速度观测（未经 IMU 融合，专供霍尔/GPS 稳态标定）
    func latestRawGPSFix() -> RawGPSSpeedFix? {
        lock.lock()
        defer { lock.unlock() }
        return latestRawGPSFixStorage
    }

    func diagnosticInfo() -> DiagnosticInfo {
        let authText: String
        switch locationManager.authorizationStatus {
        case .authorizedAlways: authText = "始终允许"
        case .authorizedWhenInUse: authText = "使用期间允许"
        case .denied: authText = "已拒绝"
        case .restricted: authText = "受限"
        case .notDetermined: authText = "尚未询问"
        @unknown default: authText = "未知"
        }
        lock.lock()
        defer { lock.unlock() }
        return DiagnosticInfo(
            locationAuthStatus: authText,
            gpsLocked: latestSnapshot.gpsLocked,
            horizontalAccuracy: latestHorizontalAccuracy,
            speedAccuracy: latestSpeedAccuracy,
            imuActive: imuRunning,
            imuForwardBiasG: fusion.currentAccelBiasG,
            isStationaryLocked: latestSnapshot.isStationaryZUPT,
            bumpIntensity: fusion.diagnostics.bumpIntensity,
            effectiveLagSec: fusion.diagnostics.effectiveLagSec,
            imuDeltaKmhOverTau: fusion.diagnostics.imuDeltaKmhOverTau
        )
    }

    @MainActor
    func requestPermissionAndStart() {
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        start()
    }

    /// 仅在九号仪表投屏运行期间开启后台定位与锁屏保活，非投屏时退后台自动省电休眠
    @MainActor
    func setBackgroundLocationEnabled(_ enabled: Bool) {
        let changed = (backgroundLocationEnabled != enabled)
        backgroundLocationEnabled = enabled
        if enabled {
            isPausedForBackground = false
            let status = locationManager.authorizationStatus
            if status == .notDetermined {
                locationManager.requestWhenInUseAuthorization()
            } else if status == .authorizedWhenInUse {
                locationManager.requestAlwaysAuthorization()
            }
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
            start()
            if changed {
                onDiagnosticEvent?(.info, "BG_LOC_ON", "投屏启动：已开启后台定位与锁屏保活", [:])
            }
        } else {
            locationManager.allowsBackgroundLocationUpdates = false
            locationManager.showsBackgroundLocationIndicator = false
            if UIApplication.shared.applicationState == .background {
                pauseForBackground()
            } else if changed {
                onDiagnosticEvent?(.info, "BG_LOC_OFF", "投屏结束：切回仅前台定位模式（退后台自动休眠省电）", [:])
            }
        }
    }

    @MainActor
    func pauseForBackground() {
        guard !backgroundLocationEnabled else { return }
        isPausedForBackground = true
        stopSensorsKeepingTrip()
        onDiagnosticEvent?(.info, "BG_SLEEP", "未投屏退入后台，已自动暂停 GPS 与 50Hz 惯导省电", [:])
    }

    @MainActor
    func resumeFromBackgroundIfNeeded() {
        guard isPausedForBackground else { return }
        isPausedForBackground = false
        start()
        onDiagnosticEvent?(.info, "FG_WAKE", "回到前台，已恢复 GPS 与 50Hz 六轴惯导采集", [:])
    }

    @MainActor
    func start() {
        lock.lock()
        if isRunning {
            lock.unlock()
            return
        }
        isRunning = true
        lock.unlock()

        if CLLocationManager.locationServicesEnabled() {
            locationManager.allowsBackgroundLocationUpdates = backgroundLocationEnabled
            locationManager.showsBackgroundLocationIndicator = backgroundLocationEnabled
            locationManager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() {
                locationManager.startUpdatingHeading()
            }
        }

        if motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 50.0
            // 使用纯六轴 `.xArbitraryZVertical`（陀螺+加速度，不依赖磁力计）：
            // 彻底免受电动车电机/电池强磁场干扰，50Hz 回调稳定零卡顿
            let refFrame: CMAttitudeReferenceFrame = .xArbitraryZVertical
            lock.lock()
            imuRunning = true
            lock.unlock()
            motionManager.startDeviceMotionUpdates(using: refFrame, to: motionQueue) { [weak self] motion, _ in
                guard let self, let motion else { return }
                let uptime = ProcessInfo.processInfo.systemUptime
                let rotMag = sqrt(
                    motion.rotationRate.x * motion.rotationRate.x
                        + motion.rotationRate.y * motion.rotationRate.y
                        + motion.rotationRate.z * motion.rotationRate.z
                )

                // CoreMotion userAcceleration 取反转换为真实物理加速度（G）
                let axDev = -motion.userAcceleration.x
                let ayDev = -motion.userAcceleration.y
                let azDev = -motion.userAcceleration.z

                // 结合 gravity == (0,0,-1) 自动校验 rotationMatrix 旋转方向，确保水平与垂直分量 100% 准确
                let m = motion.attitude.rotationMatrix
                let g = motion.gravity
                let gzTranspose = m.m13 * g.x + m.m23 * g.y + m.m33 * g.z
                let gzDirect = m.m31 * g.x + m.m32 * g.y + m.m33 * g.z
                let useTranspose = abs(gzTranspose + 1.0) <= abs(gzDirect + 1.0)

                let worldX: Double
                let worldY: Double
                let worldZ: Double
                if useTranspose {
                    worldX = m.m11 * axDev + m.m21 * ayDev + m.m31 * azDev
                    worldY = m.m12 * axDev + m.m22 * ayDev + m.m32 * azDev
                    worldZ = m.m13 * axDev + m.m23 * ayDev + m.m33 * azDev
                } else {
                    worldX = m.m11 * axDev + m.m12 * ayDev + m.m13 * azDev
                    worldY = m.m21 * axDev + m.m22 * ayDev + m.m23 * azDev
                    worldZ = m.m31 * axDev + m.m32 * ayDev + m.m33 * azDev
                }

                let sample = IMUSample(
                    eastG: worldX,
                    northG: worldY,
                    upG: worldZ,
                    deviceForwardG: -motion.userAcceleration.z,
                    rotationRateMag: rotMag,
                    timestamp: uptime
                )
                self.lock.lock()
                if self.isRunning {
                    self.latestSnapshot = self.fusion.ingestIMU(sample)
                }
                self.lock.unlock()
            }
        }
    }

    @MainActor
    func stop() {
        backgroundLocationEnabled = false
        isPausedForBackground = false
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
        stopSensorsKeepingTrip()
    }

    @MainActor
    private func stopSensorsKeepingTrip() {
        lock.lock()
        isRunning = false
        imuRunning = false
        lastValidLocation = nil
        lock.unlock()
        locationManager.stopUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.stopUpdatingHeading()
        }
        motionManager.stopDeviceMotionUpdates()
    }

    func resetTrip() {
        lock.lock()
        fusion.resetTrip()
        latestSnapshot = fusion.snapshot
        lastValidLocation = nil
        lock.unlock()
    }
}

extension LiveTelemetryManager: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let fixAge = max(0, Date().timeIntervalSince(loc.timestamp))
        let coord = GeoCoordinate(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)

        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }

        // 当起步/弱星时 loc.speed < 0，用高精度坐标差分 dist/dt 自动兜底，避免掉速
        var effectiveSpeed = loc.speed
        var effectiveSpeedAcc = loc.speedAccuracy
        if effectiveSpeed < 0,
           let prev = lastValidLocation,
           loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 35,
           prev.horizontalAccuracy >= 0 && prev.horizontalAccuracy <= 35 {
            let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
            if dt >= 0.4 && dt <= 3.0 {
                let dist = loc.distance(from: prev)
                if dist >= 1.8 && dist <= 90 {
                    effectiveSpeed = dist / dt
                    effectiveSpeedAcc = max(2.8, max(loc.horizontalAccuracy, prev.horizontalAccuracy) / 5.0)
                } else if dist < 1.2 && loc.horizontalAccuracy <= 20 && prev.horizontalAccuracy <= 20 {
                    effectiveSpeed = 0
                    effectiveSpeedAcc = 1.5
                }
            }
        }

        if loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 65 {
            lastValidLocation = loc
        }

        let sample = GPSSample(
            coordinateWGS84: coord,
            speedMetersPerSecond: max(0, effectiveSpeed),
            speedAccuracy: effectiveSpeedAcc,
            courseDegrees: loc.course,
            courseAccuracyDegrees: loc.courseAccuracy,
            horizontalAccuracy: loc.horizontalAccuracy,
            fixAgeSeconds: fixAge,
            timestamp: uptime
        )
        latestHorizontalAccuracy = loc.horizontalAccuracy >= 0 ? loc.horizontalAccuracy : nil
        latestSpeedAccuracy = effectiveSpeedAcc >= 0 ? effectiveSpeedAcc : nil
        if loc.speed >= 0 {
            latestRawGPSFixStorage = RawGPSSpeedFix(
                speedKmh: loc.speed * 3.6,
                uptime: uptime,
                horizontalAccuracy: loc.horizontalAccuracy >= 0 ? loc.horizontalAccuracy : nil,
                speedAccuracy: loc.speedAccuracy >= 0 ? loc.speedAccuracy : nil,
                fixAgeSeconds: fixAge
            )
        }
        let updated = fusion.ingestGPS(sample)
        latestSnapshot = updated
        lock.unlock()

        let speedKmh = updated.speedKmh
        let courseDeg: Double? = loc.course >= 0 ? loc.course : nil
        let hAcc: Double? = loc.horizontalAccuracy >= 0 ? loc.horizontalAccuracy : nil
        let acceptableForNav = loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 50.0 && fixAge <= 6.0
        if acceptableForNav {
            DispatchQueue.main.async { [weak self] in
                self?.onGPSLocationUpdate?(coord, speedKmh, courseDeg, hAcc)
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        lock.lock()
        if isRunning && latestSnapshot.speedKmh < 4.5 {
            latestSnapshot.headingDegrees = heading
        }
        lock.unlock()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let info = diagnosticInfo()
        let level: DiagnosticLevel = (info.locationAuthStatus.contains("拒绝") || info.locationAuthStatus.contains("受限")) ? .error : .info
        onDiagnosticEvent?(level, "GPS_AUTH", "定位权限变更：\(info.locationAuthStatus)", ["auth": info.locationAuthStatus])
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onDiagnosticEvent?(.warn, "GPS_ERR", "定位服务回报错误：\(error.localizedDescription)", [:])
    }
}
