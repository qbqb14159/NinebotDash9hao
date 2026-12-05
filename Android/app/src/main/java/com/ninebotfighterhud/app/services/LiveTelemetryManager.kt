package com.ninebotfighterhud.app.services

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import androidx.core.location.LocationListenerCompat
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticLevel
import com.ninebotfighterhud.app.core.models.BumpFilterLevel
import com.ninebotfighterhud.app.core.models.GPSLagPreset
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.telemetry.GPSSample
import com.ninebotfighterhud.app.core.telemetry.IMUSample
import com.ninebotfighterhud.app.core.telemetry.TelemetryFusionEngine
import com.ninebotfighterhud.app.core.telemetry.TelemetrySnapshot
import kotlin.math.max
import kotlin.math.sqrt

/**
 * 实时定位（Android LocationManager GPS_PROVIDER）+ 50Hz 无磁力计六轴惯导
 * （`TYPE_GAME_ROTATION_VECTOR` + `TYPE_LINEAR_ACCELERATION` + `TYPE_GYROSCOPE`），
 * 彻底免疫电动车电机/电池强磁干扰，零主线程开销。
 */
class LiveTelemetryManager(context: Context) : LocationListenerCompat, SensorEventListener {
    data class RawGPSSpeedFix(
        val speedKmh: Double,
        val uptime: Double,
        val horizontalAccuracy: Double?,
        val speedAccuracy: Double?,
        val fixAgeSeconds: Double
    )

    data class DiagnosticInfo(
        val locationAuthStatus: String,
        val gpsLocked: Boolean,
        val horizontalAccuracy: Double?,
        val speedAccuracy: Double?,
        val imuActive: Boolean,
        val imuForwardBiasG: Double,
        val isStationaryLocked: Boolean,
        val bumpIntensity: Double,
        val effectiveLagSec: Double,
        val imuDeltaKmhOverTau: Double
    )

    var onGPSLocationUpdate: ((GeoCoordinate, Double, Double?, Double?) -> Unit)? = null
    var onDiagnosticEvent: ((DiagnosticLevel, String, String, Map<String, String>) -> Unit)? = null

    private val appContext = context.applicationContext
    private val locationManager = appContext.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
    private val sensorManager = appContext.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val sensorThread = HandlerThread("NinebotHUD-IMU").apply { start() }
    private val sensorHandler = Handler(sensorThread.looper)

    private val lock = Any()
    private val fusion = TelemetryFusionEngine()
    private var latestSnapshot = TelemetrySnapshot()
    private var latestHorizontalAccuracy: Double? = null
    private var latestSpeedAccuracy: Double? = null
    private var latestRawGPSFixStorage: RawGPSSpeedFix? = null
    private var lastValidLocation: Location? = null
    private var isRunning = false
    private var locationRegistered = false
    private var imuRegistered = false
    private var imuRunning = false
    private var isPausedForBackground = false
    private var backgroundKeepAliveEnabled = false

    // 六轴无磁力计旋转矩阵与陀螺角速度（在 sensorThread 独占更新）
    private val rotationMatrix = FloatArray(9).apply {
        this[0] = 1f; this[4] = 1f; this[8] = 1f
    }
    private var hasRotationMatrix = false
    private var latestGyroMag = 0.0

    fun updateFusionConfig(lagPreset: GPSLagPreset, bumpFilter: BumpFilterLevel) {
        synchronized(lock) {
            fusion.gpsInternalLagSeconds = lagPreset.lagSeconds
            fusion.bumpFilterLevel = bumpFilter
        }
    }

    fun currentSnapshot(): TelemetrySnapshot = synchronized(lock) { latestSnapshot }

    fun latestRawGPSFix(): RawGPSSpeedFix? = synchronized(lock) { latestRawGPSFixStorage }

    fun hasFineLocationPermission(): Boolean =
        ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    fun diagnosticInfo(): DiagnosticInfo {
        val fine = hasFineLocationPermission()
        val bg = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED
        } else fine
        val authText = when {
            fine && bg -> "始终允许"
            fine -> "使用期间允许"
            else -> "未授权"
        }
        return synchronized(lock) {
            DiagnosticInfo(
                locationAuthStatus = authText,
                gpsLocked = latestSnapshot.gpsLocked,
                horizontalAccuracy = latestHorizontalAccuracy,
                speedAccuracy = latestSpeedAccuracy,
                imuActive = imuRunning,
                imuForwardBiasG = fusion.currentAccelBiasG,
                isStationaryLocked = latestSnapshot.isStationaryZUPT,
                bumpIntensity = fusion.diagnostics.bumpIntensity,
                effectiveLagSec = fusion.diagnostics.effectiveLagSec,
                imuDeltaKmhOverTau = fusion.diagnostics.imuDeltaKmhOverTau
            )
        }
    }

    fun setBackgroundKeepAliveEnabled(enabled: Boolean) {
        backgroundKeepAliveEnabled = enabled
        if (enabled) {
            isPausedForBackground = false
            start()
        }
    }

    fun pauseForBackground() {
        if (backgroundKeepAliveEnabled) return
        isPausedForBackground = true
        stopSensorsKeepingTrip()
        onDiagnosticEvent?.invoke(DiagnosticLevel.INFO, "BG_SLEEP", "未投屏退入后台，已自动暂停 GPS 与 50Hz 惯导省电", emptyMap())
    }

    fun resumeFromBackgroundIfNeeded() {
        if (!isPausedForBackground) return
        isPausedForBackground = false
        start()
        onDiagnosticEvent?.invoke(DiagnosticLevel.INFO, "FG_WAKE", "回到前台，已恢复 GPS 与 50Hz 六轴惯导采集", emptyMap())
    }

    @SuppressLint("MissingPermission")
    fun start() {
        val needLocation: Boolean
        val needImu: Boolean
        synchronized(lock) {
            isRunning = true
            needLocation = !locationRegistered
            needImu = !imuRegistered
        }

        val lm = locationManager
        if (needLocation && hasFineLocationPermission() && lm != null) {
            var registeredAny = false
            runCatching {
                if (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                    lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 500L, 0f, this, sensorThread.looper)
                    registeredAny = true
                }
                if (lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                    lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 4000L, 10f, this, sensorThread.looper)
                    registeredAny = true
                }
            }.onFailure { e ->
                onDiagnosticEvent?.invoke(DiagnosticLevel.WARN, "GPS_START_ERR", "定位启动异常：${e.localizedMessage}", emptyMap())
            }
            if (registeredAny) {
                synchronized(lock) { locationRegistered = true }
            }
        }

        if (needImu && sensorManager != null) {
            val gameRot = sensorManager.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            val linAccel = sensorManager.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION)
            val gyro = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
            val samplingUs = 20_000 // 50Hz
            var active = false
            if (gameRot != null) {
                sensorManager.registerListener(this, gameRot, samplingUs, sensorHandler)
            }
            if (linAccel != null) {
                sensorManager.registerListener(this, linAccel, samplingUs, sensorHandler)
                active = true
            }
            if (gyro != null) {
                sensorManager.registerListener(this, gyro, samplingUs, sensorHandler)
            }
            synchronized(lock) {
                imuRegistered = true
                imuRunning = active
            }
        }
    }

    fun stop() {
        backgroundKeepAliveEnabled = false
        isPausedForBackground = false
        stopSensorsKeepingTrip()
    }

    private fun stopSensorsKeepingTrip() {
        synchronized(lock) {
            isRunning = false
            locationRegistered = false
            imuRegistered = false
            imuRunning = false
            lastValidLocation = null
        }
        runCatching { locationManager?.removeUpdates(this) }
        runCatching { sensorManager?.unregisterListener(this) }
    }

    fun resetTrip() {
        synchronized(lock) {
            fusion.resetTrip()
            latestSnapshot = fusion.snapshot
            lastValidLocation = null
        }
    }

    fun shutdown() {
        stop()
        sensorThread.quitSafely()
    }

    // MARK: - SensorEventListener (50Hz IMU on sensorThread)

    override fun onSensorChanged(event: SensorEvent) {
        when (event.sensor.type) {
            Sensor.TYPE_GAME_ROTATION_VECTOR -> {
                SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)
                hasRotationMatrix = true
            }
            Sensor.TYPE_GYROSCOPE -> {
                val gx = event.values[0].toDouble()
                val gy = event.values[1].toDouble()
                val gz = event.values[2].toDouble()
                latestGyroMag = sqrt(gx * gx + gy * gy + gz * gz)
            }
            Sensor.TYPE_LINEAR_ACCELERATION -> {
                val uptime = SystemClock.elapsedRealtime() / 1000.0
                val ax = event.values[0].toDouble() / 9.80665
                val ay = event.values[1].toDouble() / 9.80665
                val az = event.values[2].toDouble() / 9.80665

                val eastG: Double
                val northG: Double
                val upG: Double
                if (hasRotationMatrix) {
                    val r = rotationMatrix
                    eastG = r[0] * ax + r[1] * ay + r[2] * az
                    northG = r[3] * ax + r[4] * ay + r[5] * az
                    upG = r[6] * ax + r[7] * ay + r[8] * az
                } else {
                    eastG = 0.0
                    northG = 0.0
                    upG = az
                }

                val sample = IMUSample(
                    eastG = eastG,
                    northG = northG,
                    upG = upG,
                    deviceForwardG = -az,
                    rotationRateMag = latestGyroMag,
                    timestamp = uptime
                )
                synchronized(lock) {
                    if (isRunning) {
                        latestSnapshot = fusion.ingestIMU(sample)
                    }
                }
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    // MARK: - LocationListener

    override fun onLocationChanged(loc: Location) {
        val uptime = SystemClock.elapsedRealtime() / 1000.0
        val fixAge = max(0.0, (SystemClock.elapsedRealtimeNanos() - loc.elapsedRealtimeNanos) / 1_000_000_000.0)
        val coord = GeoCoordinate(loc.latitude, loc.longitude)

        val hAcc = if (loc.hasAccuracy()) loc.accuracy.toDouble() else -1.0
        val course = if (loc.hasBearing()) loc.bearing.toDouble() else -1.0
        val updated: TelemetrySnapshot
        synchronized(lock) {
            if (!isRunning) return
            var effectiveSpeed = if (loc.hasSpeed()) loc.speed.toDouble() else -1.0
            var effectiveSpeedAcc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && loc.hasSpeedAccuracy()) {
                loc.speedAccuracyMetersPerSecond.toDouble()
            } else -1.0

            val prev = lastValidLocation
            if (effectiveSpeed < 0.0 && prev != null && hAcc in 0.0..35.0 && prev.accuracy in 0f..35f) {
                val dt = (loc.elapsedRealtimeNanos - prev.elapsedRealtimeNanos) / 1_000_000_000.0
                if (dt in 0.4..3.0) {
                    val dist = loc.distanceTo(prev).toDouble()
                    if (dist in 1.8..90.0) {
                        effectiveSpeed = dist / dt
                        effectiveSpeedAcc = max(2.8, max(hAcc, prev.accuracy.toDouble()) / 5.0)
                    } else if (dist < 1.2 && hAcc <= 20.0 && prev.accuracy <= 20f) {
                        effectiveSpeed = 0.0
                        effectiveSpeedAcc = 1.5
                    }
                }
            }

            if (hAcc in 0.0..65.0) lastValidLocation = loc

            val courseAcc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && loc.hasBearingAccuracy()) {
                loc.bearingAccuracyDegrees.toDouble()
            } else -1.0

            latestHorizontalAccuracy = hAcc.takeIf { it >= 0.0 }
            latestSpeedAccuracy = effectiveSpeedAcc.takeIf { it >= 0.0 }
            if (loc.hasSpeed() && loc.speed >= 0f && loc.provider == LocationManager.GPS_PROVIDER) {
                latestRawGPSFixStorage = RawGPSSpeedFix(
                    speedKmh = loc.speed.toDouble() * 3.6,
                    uptime = uptime,
                    horizontalAccuracy = hAcc.takeIf { it >= 0.0 },
                    speedAccuracy = effectiveSpeedAcc.takeIf { it >= 0.0 },
                    fixAgeSeconds = fixAge
                )
            }

            val sample = GPSSample(
                coordinateWGS84 = coord,
                speedMetersPerSecond = max(0.0, effectiveSpeed),
                speedAccuracy = effectiveSpeedAcc,
                courseDegrees = course,
                courseAccuracyDegrees = courseAcc,
                horizontalAccuracy = if (hAcc >= 0.0) hAcc else 999.0,
                fixAgeSeconds = fixAge,
                timestamp = uptime
            )
            updated = fusion.ingestGPS(sample)
            latestSnapshot = updated
        }

        val courseDeg: Double? = if (course >= 0.0) course else null
        val hAccOpt: Double? = if (hAcc >= 0.0) hAcc else null
        val acceptableForNav = hAcc >= 0.0 && hAcc <= 50.0 && fixAge <= 6.0
        if (acceptableForNav) {
            mainHandler.post {
                onGPSLocationUpdate?.invoke(coord, updated.speedKmh, courseDeg, hAccOpt)
            }
        }
    }
}
