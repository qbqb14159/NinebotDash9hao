// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.sensor

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.GnssStatus
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.zyfzsi.ninebotdash.core.custom.AltitudeFusionFilter
import com.zyfzsi.ninebotdash.core.custom.RideAltitudeSource
import com.zyfzsi.ninebotdash.core.navigation.BackgroundGPSWatchdogDecision
import com.zyfzsi.ninebotdash.core.navigation.BackgroundGPSWatchdogState
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import com.zyfzsi.ninebotdash.core.telemetry.SpeedFusionEngine
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Pure Android 10+/11+ (API 29+/30+) incremental location permission rules.
 *
 * Per Android 11+ (`targetSdk >= 30`) platform rules, `ACCESS_FINE_LOCATION` and
 * `ACCESS_BACKGROUND_LOCATION` MUST NEVER be requested in the same runtime prompt — doing so
 * causes the OS to silently ignore the entire request. Step 1 requests foreground location (+
 * notification permission on API 33+); Step 2 requests `ACCESS_BACKGROUND_LOCATION` separately
 * only after foreground location is granted.
 */
object LocationPermissionPolicy {
    fun foregroundPermissions(sdkInt: Int): List<String> = buildList {
        add(Manifest.permission.ACCESS_FINE_LOCATION)
        add(Manifest.permission.ACCESS_COARSE_LOCATION)
        if (sdkInt >= Build.VERSION_CODES.TIRAMISU) {
            add(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    fun missingForegroundPermissions(sdkInt: Int, grantedPermissions: Set<String>): List<String> {
        val missing = foregroundPermissions(sdkInt).filter { it !in grantedPermissions }.toMutableList()
        // Android 12+ (API 31+) requires requesting ACCESS_COARSE_LOCATION alongside ACCESS_FINE_LOCATION
        // even when upgrading from approximate to precise location; requesting FINE alone is ignored.
        if (sdkInt >= Build.VERSION_CODES.S &&
            Manifest.permission.ACCESS_FINE_LOCATION in missing &&
            Manifest.permission.ACCESS_COARSE_LOCATION !in missing
        ) {
            val fineIdx = missing.indexOf(Manifest.permission.ACCESS_FINE_LOCATION)
            missing.add(fineIdx + 1, Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        return missing
    }

    fun isBackgroundLocationGranted(
        sdkInt: Int,
        hasFineLocation: Boolean,
        hasRawBackgroundLocation: Boolean
    ): Boolean = if (sdkInt < Build.VERSION_CODES.Q) {
        hasFineLocation
    } else {
        hasFineLocation && hasRawBackgroundLocation
    }

    fun needsSeparateBackgroundRequest(
        sdkInt: Int,
        hasFineLocation: Boolean,
        hasRawBackgroundLocation: Boolean
    ): Boolean = sdkInt >= Build.VERSION_CODES.Q && hasFineLocation && !hasRawBackgroundLocation

    fun shouldPromptBackgroundUpgrade(
        sdkInt: Int,
        hasFineLocation: Boolean,
        hasRawBackgroundLocation: Boolean,
        alreadyPrompted: Boolean
    ): Boolean = !alreadyPrompted && needsSeparateBackgroundRequest(
        sdkInt = sdkInt,
        hasFineLocation = hasFineLocation,
        hasRawBackgroundLocation = hasRawBackgroundLocation
    )
}

/**
 * Pure Android `LocationManager.GPS_PROVIDER` + 50 Hz magnetometer-free 6-axis IMU provider
 * (zero Google Play Services dependency).
 *
 * Uses `TYPE_GAME_ROTATION_VECTOR` (6-axis gyro+accel, immune to electric motor magnetic interference)
 * + `TYPE_LINEAR_ACCELERATION` (already physical m/s², rotated via `getRotationMatrixFromVector`)
 * + `TYPE_GYROSCOPE` fed into `:core`'s [SpeedFusionEngine] (Smith Predictor + ZUPT).
 */
class AndroidLocationMotionProvider(private val appContext: Context) : SensorEventListener, LocationListener {

    private val lock = Any()
    private val lifecycleLock = Any()
    private val fusion = SpeedFusionEngine()
    private val sensorManager = appContext.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
    private val locationManager = appContext.getSystemService(Context.LOCATION_SERVICE) as? LocationManager

    private var sensorThread: HandlerThread? = null
    private val watchdogHandler: Handler? = runCatching { Looper.getMainLooper()?.let(::Handler) }.getOrNull()
    private var watchdogRunning = false
    private val watchdogState = BackgroundGPSWatchdogState()
    private var lastAccuracyDropLogUptime = Double.NEGATIVE_INFINITY
    private var backgroundLocationEnabled = false
    private var isNavigationActiveForWatchdog = false
    private var externalVehicleSpeedKmh = 0.0
    private var externalVehicleSpeedUptime = Double.NEGATIVE_INFINITY
    private val watchdogRunnable = object : Runnable {
        override fun run() {
            checkBackgroundLocationStall()
            synchronized(lifecycleLock) {
                if (watchdogRunning) {
                    watchdogHandler?.postDelayed(this, 5_000L)
                }
            }
        }
    }
    @Volatile
    private var started = false
    @Volatile
    private var pausedForBackground = false
    @Volatile
    private var imuListening = false
    @Volatile
    private var locationListening = false

    private val rotMatrix = FloatArray(9)
    private val orientation = FloatArray(3)
    private var hasRotationMatrix = false
    private var latestGyroMag = 0.0

    data class LiveGpsCoordinate(
        val latitude: Double,
        val longitude: Double,
        val accuracyMeters: Double,
        val bearingDegrees: Double?,
        val fixUptimeSec: Double
    )

    data class LatestGpsSampleMetadata(
        val sampleTimestampSec: Double,
        val receivedUptimeSec: Double,
        val initialFixAgeSec: Double,
        val speedKmh: Double?,
        val horizontalAccuracyMeters: Double,
        val speedAccuracyMps: Double?,
        val hasValidFix: Boolean
    ) {
        fun ageSeconds(atUptimeSec: Double): Double =
            max(0.0, initialFixAgeSec + max(0.0, atUptimeSec - receivedUptimeSec))
    }

    private var maxSpeedKmh = 0.0
    private var tripDistanceMeters = 0.0
    private var tripStartedMs: Long? = null
    private val speedMonitor = GpsSpeedMonitor<Location> { a, b -> a.distanceTo(b).toDouble() }
    private val gpsDiagnostics = GpsDiagnostics()
    internal var gpsContext: ((Double) -> GpsContext)? = null
    private var gnssCallback: GnssStatus.Callback? = null
    private var gnssSignal: GnssSignal? = null
    private var lastCourseAnchorLocation: Location? = null
    private var latestValidCoordinate: LiveGpsCoordinate? = null
    private var latestGpsSample: LatestGpsSampleMetadata? = null
    private var recordingSpeedTime: Double? = null
    fun recordingSpeedAge(now: Double): Double? = synchronized(lock) {
        if (latestGpsSample == null) null else recordingSpeedTime?.let { now - it }
    }
    private val altitudeFilter = AltitudeFusionFilter()
    private var baroBaseAltitudeMeters: Double? = null
    private var altitudeMeters = 0.0
    private var hasValidAltitude = false
    private var altitudeSource: RideAltitudeSource = RideAltitudeSource.UNKNOWN
    private var headingDegrees = 0.0
    private var gpsAccuracyMeters = -1.0
    private var hasGpsFix = false

    private var rawRollDeg = 0.0
    private var rollZeroOffsetDeg = 0.0
    private var smoothedLeanDeg = 0.0
    private var maxLeftLeanDeg = 0.0
    private var maxRightLeanDeg = 0.0

    private val speedHistory = ArrayList<Double>(64)
    private var lastHistoryRecordedSec = 0.0
    private var lastGpsDiagLogSec = 0.0

    private var loggedFirstImuSample = false
    private var imuRateWindowStartSec = 0.0
    private var imuRateWindowCount = 0
    private var measuredImuHz = 0.0

    var onLog: ((String) -> Unit)? = null

    fun setBackgroundLocationEnabled(enabled: Boolean) {
        val shouldRunWatchdog: Boolean
        synchronized(lock) {
            backgroundLocationEnabled = enabled
            shouldRunWatchdog = backgroundLocationEnabled || isNavigationActiveForWatchdog
        }
        syncWatchdogTimer(shouldRunWatchdog)
    }

    fun setNavigationActive(active: Boolean) {
        val nowUptime = SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0
        val shouldRunWatchdog: Boolean
        synchronized(lock) {
            val changed = isNavigationActiveForWatchdog != active
            isNavigationActiveForWatchdog = active
            if (changed && active) {
                watchdogState.reset(atNow = nowUptime)
            }
            shouldRunWatchdog = backgroundLocationEnabled || isNavigationActiveForWatchdog
        }
        syncWatchdogTimer(shouldRunWatchdog)
    }

    fun updateExternalVehicleSpeedKmh(
        speedKmh: Double,
        atUptimeSec: Double = SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0
    ) {
        if (!speedKmh.isFinite() || speedKmh < 0.0 || !atUptimeSec.isFinite()) return
        synchronized(lock) {
            externalVehicleSpeedKmh = speedKmh
            externalVehicleSpeedUptime = atUptimeSec
        }
    }

    private fun syncWatchdogTimer(shouldRun: Boolean) {
        synchronized(lifecycleLock) {
            val wantActive = shouldRun && started && !pausedForBackground
            if (wantActive && !watchdogRunning) {
                watchdogRunning = true
                watchdogHandler?.removeCallbacks(watchdogRunnable)
                watchdogHandler?.postDelayed(watchdogRunnable, 5_000L)
            } else if (!wantActive && watchdogRunning) {
                watchdogRunning = false
                watchdogHandler?.removeCallbacks(watchdogRunnable)
            }
        }
    }

    private var lastWatchdogSkipLogSec = -1e9

    internal fun evaluateBackgroundLocationStallAt(
        nowUptimeSec: Double,
        isLocationUpdatingOverride: Boolean? = null
    ): BackgroundGPSWatchdogDecision = synchronized(lock) {
        val externalMoving = externalVehicleSpeedUptime.isFinite() &&
            (nowUptimeSec - externalVehicleSpeedUptime) <= 5.0 &&
            externalVehicleSpeedKmh >= 3.0
        val isMoving = externalMoving || fusion.speedKmh >= 3.0
        watchdogState.evaluate(
            atNow = nowUptimeSec,
            backgroundLocationEnabled = backgroundLocationEnabled,
            isLocationUpdating = isLocationUpdatingOverride ?: (locationListening && !pausedForBackground),
            isNavigationActive = isNavigationActiveForWatchdog,
            isVehicleMoving = isMoving
        )
    }

    internal fun recordWatchdogLocationFix(
        atNowUptimeSec: Double,
        accuracyMeters: Double,
        fixAgeSeconds: Double
    ) {
        synchronized(lock) {
            watchdogState.recordLocationCallback(
                receivedAtUptime = atNowUptimeSec,
                accuracyMeters = accuracyMeters,
                fixAgeSeconds = fixAgeSeconds
            )
        }
    }

    internal fun configureWatchdogStateForTest(
        backgroundEnabled: Boolean,
        navigationActive: Boolean,
        resetAtUptimeSec: Double
    ) {
        synchronized(lock) {
            backgroundLocationEnabled = backgroundEnabled
            isNavigationActiveForWatchdog = navigationActive
            watchdogState.reset(atNow = resetAtUptimeSec)
            externalVehicleSpeedKmh = 0.0
            externalVehicleSpeedUptime = Double.NEGATIVE_INFINITY
        }
    }

    private fun checkBackgroundLocationStall() {
        val now = SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0
        val decision = evaluateBackgroundLocationStallAt(now)
        decision.diagnosticLog?.let { onLog?.invoke(it) }
        if (decision.shouldRestartLocation) {
            var restarted = false
            var skipReason: String? = null
            synchronized(lifecycleLock) {
                when {
                    !started || pausedForBackground -> skipReason = "定位服务未运行或已暂停"
                    !hasLocationPermission() -> skipReason = "缺少定位权限"
                    else -> {
                        stopGpsUpdates()
                        startGpsUpdates()
                        restarted = true
                    }
                }
            }
            if (!restarted && skipReason != null && (now - lastWatchdogSkipLogSec) >= 15.0) {
                lastWatchdogSkipLogSec = now
                onLog?.invoke("后台定位看门狗跳过自愈重启：$skipReason")
            }
        }
    }

    var imuFusionEnabled: Boolean
        get() = synchronized(lock) { fusion.fusionEnabled }
        set(value) = synchronized(lock) { fusion.fusionEnabled = value }

    var gpsInternalLagSeconds: Double
        get() = synchronized(lock) { fusion.gpsInternalLagSeconds }
        set(value) = synchronized(lock) { fusion.gpsInternalLagSeconds = value }

    val latestCoordinate: LiveGpsCoordinate?
        get() = synchronized(lock) { latestValidCoordinate }

    val latestGpsSampleMetadata: LatestGpsSampleMetadata?
        get() = synchronized(lock) { latestGpsSample }

    companion object {
        fun resolveFreshValidCoordinate(
            coord: LiveGpsCoordinate?,
            atUptimeSec: Double,
            maxAgeSec: Double = 3.0
        ): LiveGpsCoordinate? {
            if (coord == null) return null
            if (!coord.latitude.isFinite() || !coord.longitude.isFinite()) return null
            if (coord.latitude !in -90.0..90.0 || coord.longitude !in -180.0..180.0) return null
            if (coord.latitude == 0.0 && coord.longitude == 0.0) return null
            if (!atUptimeSec.isFinite() || !coord.fixUptimeSec.isFinite()) return null
            val age = max(0.0, atUptimeSec - coord.fixUptimeSec)
            if (age > maxAgeSec) return null
            return coord
        }
    }

    fun freshCoordinate(atUptimeSec: Double, maxAgeSec: Double = 3.0): Pair<LiveGpsCoordinate, Double?>? = synchronized(lock) {
        val valid = resolveFreshValidCoordinate(latestValidCoordinate, atUptimeSec = atUptimeSec, maxAgeSec = maxAgeSec)
            ?: return@synchronized null
        valid to latestGpsSample?.speedKmh
    }

    fun hasLocationPermission(): Boolean =
        ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    fun hasBackgroundLocationPermission(): Boolean {
        val hasRawBg = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_BACKGROUND_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        return LocationPermissionPolicy.isBackgroundLocationGranted(
            sdkInt = Build.VERSION.SDK_INT,
            hasFineLocation = hasLocationPermission(),
            hasRawBackgroundLocation = hasRawBg
        )
    }

    fun start() {
        var missingPermLog = false
        synchronized(lifecycleLock) {
            if (started) {
                if (!pausedForBackground && !locationListening && hasLocationPermission()) {
                    startGpsUpdates()
                }
                return
            }
            started = true
            val thread = HandlerThread("NinebotDash-Sensors").apply { start() }
            sensorThread = thread
            if (!pausedForBackground) {
                synchronized(lock) {
                    watchdogState.reset(atNow = SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0)
                }
                startImuSensors(thread)
                if (hasLocationPermission()) {
                    startGpsUpdates()
                } else {
                    missingPermLog = true
                }
            }
        }
        syncWatchdogTimer(synchronized(lock) { backgroundLocationEnabled || isNavigationActiveForWatchdog })
        if (missingPermLog) {
            onLog?.invoke("尚未授予精确定位权限，暂无法读取 GPS 车速（可在设置或首页授权）")
        }
    }

    fun onPermissionGranted() {
        var startedNow = false
        synchronized(lifecycleLock) {
            if (started && !pausedForBackground && !locationListening && hasLocationPermission()) {
                startGpsUpdates()
                startedNow = locationListening
            }
        }
        if (startedNow) {
            val bgHint = if (hasBackgroundLocationPermission()) {
                "后台始终允许已就绪"
            } else {
                "当前仅前台允许，锁屏骑行建议在设置中开启「后台定位权限 → 始终允许」"
            }
            onLog?.invoke("GPS 定位权限已就绪（原生 GNSS 多普勒 + 50Hz Smith Predictor 延迟补偿；$bgHint）")
        }
    }

    /**
     * Pauses GPS and 50 Hz IMU sensor collection when entering background without active streaming,
     * preserving trip totals while clearing transient fusion state.
     */
    fun pauseForBackground() {
        var didPauseActiveSensors = false
        synchronized(lifecycleLock) {
            if (pausedForBackground) return
            pausedForBackground = true
            if (imuListening) {
                runCatching { sensorManager?.unregisterListener(this) }
                imuListening = false
                didPauseActiveSensors = true
            }
            if (locationListening) {
                stopGpsUpdates()
                didPauseActiveSensors = true
            }
            if (watchdogRunning) {
                watchdogRunning = false
                watchdogHandler?.removeCallbacks(watchdogRunnable)
            }
        }
        synchronized(lock) {
            fusion.reset()
            speedMonitor.reset()
            lastCourseAnchorLocation = null
            latestValidCoordinate = null
            latestGpsSample = null
            altitudeFilter.reset()
            baroBaseAltitudeMeters = null
            altitudeMeters = 0.0
            hasValidAltitude = false
            altitudeSource = RideAltitudeSource.UNKNOWN
            hasGpsFix = false
            gpsAccuracyMeters = -1.0
            hasRotationMatrix = false
            latestGyroMag = 0.0
            imuRateWindowStartSec = 0.0
            imuRateWindowCount = 0
            measuredImuHz = 0.0
        }
        if (didPauseActiveSensors) {
            onLog?.invoke("未开启投屏，退入后台已暂停 GPS 与惯导采集")
        }
    }

    /** Resumes GPS and 50 Hz IMU when returning to foreground or starting projection. */
    fun resumeFromBackgroundIfNeeded() {
        var didResume = false
        synchronized(lifecycleLock) {
            if (!pausedForBackground) return
            pausedForBackground = false
            if (!started) return
            var thread = sensorThread
            if (thread == null || !thread.isAlive) {
                thread = HandlerThread("NinebotDash-Sensors").apply { start() }
                sensorThread = thread
            }
            if (!imuListening) {
                startImuSensors(thread)
            }
            synchronized(lock) {
                watchdogState.reset(atNow = SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0)
            }
            if (!locationListening && hasLocationPermission()) {
                startGpsUpdates()
            }
            didResume = true
        }
        syncWatchdogTimer(synchronized(lock) { backgroundLocationEnabled || isNavigationActiveForWatchdog })
        if (didResume) {
            onLog?.invoke("回到前台或开始投屏，已恢复 GPS 与惯导采集")
        }
    }

    fun stop() {
        synchronized(lifecycleLock) {
            if (!started) return
            started = false
            pausedForBackground = false
            if (imuListening) {
                runCatching { sensorManager?.unregisterListener(this) }
                imuListening = false
            }
            if (locationListening) {
                stopGpsUpdates()
            }
            if (watchdogRunning) {
                watchdogRunning = false
                watchdogHandler?.removeCallbacks(watchdogRunnable)
            }
            sensorThread?.quitSafely()
            sensorThread = null
        }
        synchronized(lock) {
            fusion.reset()
            speedMonitor.reset()
            lastCourseAnchorLocation = null
            latestValidCoordinate = null
            latestGpsSample = null
            hasGpsFix = false
            gpsAccuracyMeters = -1.0
            altitudeFilter.reset()
            baroBaseAltitudeMeters = null
            altitudeMeters = 0.0
            hasValidAltitude = false
            altitudeSource = RideAltitudeSource.UNKNOWN
        }
    }

    fun zeroLeanAngle() {
        synchronized(lock) {
            rollZeroOffsetDeg = rawRollDeg
            smoothedLeanDeg = 0.0
        }
        onLog?.invoke("压弯倾角已归零校准")
    }

    fun resetTrip() {
        synchronized(lock) {
            maxSpeedKmh = 0.0
            tripDistanceMeters = 0.0
            tripStartedMs = System.currentTimeMillis()
            speedMonitor.reset()
            lastCourseAnchorLocation = null
            altitudeFilter.reset()
            baroBaseAltitudeMeters = null
            altitudeMeters = 0.0
            hasValidAltitude = false
            altitudeSource = RideAltitudeSource.UNKNOWN
            maxLeftLeanDeg = 0.0
            maxRightLeanDeg = 0.0
            speedHistory.clear()
        }
        onLog?.invoke("本次骑行里程与极速记录已清零")
    }

    data class ControllerLeadDiag(
        val imuDeltaKmh: Double,
        val rawGpsSpeedKmh: Double,
        val forwardAccelMps2: Double
    )

    fun controllerLeadDiagnostics(windowSec: Double, nowUptime: Double): ControllerLeadDiag =
        synchronized(lock) {
            ControllerLeadDiag(
                imuDeltaKmh = fusion.recentForwardDeltaKmh(windowSec, nowUptime),
                rawGpsSpeedKmh = fusion.latestRawGpsSpeedKmh,
                forwardAccelMps2 = fusion.forwardG * 9.80665
            )
        }

    fun currentSnapshot(
        dashboardConnected: Boolean,
        maxScaleKmh: Double,
        batteryLevel: Double,
        isCharging: Boolean
    ): TelemetrySnapshot = synchronized(lock) {
        val nowMs = System.currentTimeMillis()
        val nowUptimeSec = SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0
        val durationSec = tripStartedMs?.let { max(0.0, (nowMs - it) / 1000.0) } ?: 0.0
        val tripKm = tripDistanceMeters / 1000.0
        val avgKmh = if (durationSec >= 5.0) (tripKm / (durationSec / 3600.0)) else 0.0
        fusion.expireGPSOnlySpeed(nowUptimeSec)
        val currentSpeed = fusion.speedKmh
        if (currentSpeed > maxSpeedKmh) maxSpeedKmh = currentSpeed
        val gpsFresh = hasGpsFix && (latestGpsSample?.ageSeconds(nowUptimeSec)?.let { it <= 5.0 } ?: false)
        val effectiveAltValid = hasValidAltitude && (gpsFresh || altitudeSource == RideAltitudeSource.BAROMETRIC)
        val effectiveAltSource = if (effectiveAltValid) altitudeSource else RideAltitudeSource.UNKNOWN

        TelemetrySnapshot(
            speedKmh = currentSpeed,
            maxSpeedKmh = maxSpeedKmh,
            avgSpeedKmh = avgKmh,
            tripDistanceKm = tripKm,
            tripDurationSec = durationSec,
            altitudeMeters = if (effectiveAltValid) altitudeMeters else 0.0,
            hasValidAltitude = effectiveAltValid,
            altitudeSource = effectiveAltSource,
            headingDegrees = headingDegrees,
            gpsAccuracyMeters = gpsAccuracyMeters,
            hasGPSFix = gpsFresh,
            leanAngleDeg = smoothedLeanDeg,
            maxLeftLeanDeg = maxLeftLeanDeg,
            maxRightLeanDeg = maxRightLeanDeg,
            longitudinalG = fusion.forwardG,
            batteryLevel = batteryLevel,
            isCharging = isCharging,
            speedHistory = speedHistory.toList(),
            timestampMs = nowMs,
            isSimulated = false,
            dashboardConnected = dashboardConnected,
            maxScaleKmh = maxScaleKmh,
            telemetrySource = TelemetrySource.GPS_IMU
        )
    }

    @SuppressLint("MissingPermission")
    private fun startGpsUpdates() {
        val lm = locationManager ?: return
        val looper = sensorThread?.looper ?: appContext.mainLooper
        try {
            if (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 200L, 0f, this, looper)
                locationListening = true
                startGnssStatus(lm, looper)
            } else {
                onLog?.invoke("系统 GPS 开关未开启，请在下拉菜单开启位置信息")
            }
        } catch (t: Throwable) {
            onLog?.invoke("启动 GPS 监听失败：${t.message}")
        }
    }

    // The status listener uses the same fine-location grant and lifetime as GPS updates.
    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun startGnssStatus(lm: LocationManager, looper: Looper) {
        val callback = object : GnssStatus.Callback() {
            override fun onStopped() {
                synchronized(lock) { if (gnssCallback === this) gnssSignal = null }
            }

            override fun onSatelliteStatusChanged(status: GnssStatus) {
                var used = 0
                var count = 0
                var sum = 0.0
                for (i in 0 until status.satelliteCount) {
                    if (status.usedInFix(i)) used++
                    val cn0 = status.getCn0DbHz(i)
                    if (cn0.isFinite() && cn0 > 0f) {
                        sum += cn0
                        count++
                    }
                }
                val signal = GnssSignal(SystemClock.elapsedRealtimeNanos() / 1e9, status.satelliteCount,
                    used, if (count == 0) null else sum / count)
                synchronized(lock) { if (gnssCallback === this) gnssSignal = signal }
            }
        }
        // Some devices support GPS fixes but not satellite status reporting.
        try {
            if (lm.registerGnssStatusCallback(callback, Handler(looper))) {
                synchronized(lock) { gnssCallback = callback }
            }
        } catch (_: SecurityException) {
            onLog?.invoke("无权读取 GNSS 卫星状态")
        } catch (_: UnsupportedOperationException) {
            onLog?.invoke("设备不支持 GNSS 卫星状态")
        }
    }

    private fun stopGpsUpdates() {
        val callback = synchronized(lock) {
            val old = gnssCallback
            gnssCallback = null
            gnssSignal = null
            old
        }
        if (callback != null) runCatching { locationManager?.unregisterGnssStatusCallback(callback) }
        runCatching { locationManager?.removeUpdates(this) }
        locationListening = false
    }

    private fun startImuSensors(thread: HandlerThread) {
        val sm = sensorManager ?: return
        val handler = android.os.Handler(thread.looper)
        val rotSensor = sm.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            ?: sm.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
        val linAcc = sm.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION)
        val gyro = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
        val pressureSensor = sm.getDefaultSensor(Sensor.TYPE_PRESSURE)

        if (pressureSensor != null) {
            sm.registerListener(this, pressureSensor, 200_000, handler)
            imuListening = true
        }

        if (rotSensor == null || linAcc == null) {
            onLog?.invoke("设备缺少 6 轴惯导传感器，将退化为纯 GPS 测速")
            return
        }
        val periodUs = 20_000 // 50 Hz
        sm.registerListener(this, rotSensor, periodUs, handler)
        sm.registerListener(this, linAcc, periodUs, handler)
        if (gyro != null) {
            sm.registerListener(this, gyro, periodUs, handler)
        }
        imuListening = true
        onLog?.invoke("50Hz 六轴惯导已启动（GAME_ROTATION_VECTOR，免电机磁干扰）")
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (pausedForBackground) return
        when (event.sensor.type) {
            Sensor.TYPE_GAME_ROTATION_VECTOR, Sensor.TYPE_ROTATION_VECTOR -> {
                SensorManager.getRotationMatrixFromVector(rotMatrix, event.values)
                SensorManager.getOrientation(rotMatrix, orientation)
                val rollDeg = Math.toDegrees(orientation[2].toDouble())
                synchronized(lock) {
                    if (pausedForBackground) return
                    hasRotationMatrix = true
                    rawRollDeg = rollDeg
                    val rel = (rollDeg - rollZeroOffsetDeg).coerceIn(-65.0, 65.0)
                    smoothedLeanDeg = smoothedLeanDeg * 0.65 + rel * 0.35
                }
            }

            Sensor.TYPE_GYROSCOPE -> {
                val gx = event.values[0].toDouble()
                val gy = event.values[1].toDouble()
                val gz = event.values[2].toDouble()
                val mag = sqrt(gx * gx + gy * gy + gz * gz)
                synchronized(lock) {
                    if (pausedForBackground) return
                    latestGyroMag = mag
                }
            }

            Sensor.TYPE_LINEAR_ACCELERATION -> {
                val uptimeSec = event.timestamp / 1_000_000_000.0
                // Android TYPE_LINEAR_ACCELERATION is already physical acceleration (m/s^2) in device frame.
                val ax = event.values[0].toDouble()
                val ay = event.values[1].toDouble()
                val az = event.values[2].toDouble()

                var firstLog: String? = null
                synchronized(lock) {
                    if (pausedForBackground || !hasRotationMatrix) return
                    val worldX = rotMatrix[0] * ax + rotMatrix[1] * ay + rotMatrix[2] * az
                    val worldY = rotMatrix[3] * ax + rotMatrix[4] * ay + rotMatrix[5] * az
                    val rotMag = latestGyroMag
                    if (!loggedFirstImuSample) {
                        loggedFirstImuSample = true
                        imuRateWindowStartSec = uptimeSec
                        imuRateWindowCount = 0
                        firstLog = String.format(
                            Locale.US,
                            "50Hz 惯导传感器首帧就绪（延迟补偿 τ=%.1fs）",
                            fusion.gpsInternalLagSeconds
                        )
                    } else {
                        imuRateWindowCount += 1
                        val elapsed = uptimeSec - imuRateWindowStartSec
                        if (elapsed >= 2.0) {
                            measuredImuHz = imuRateWindowCount / elapsed
                            imuRateWindowStartSec = uptimeSec
                            imuRateWindowCount = 0
                        }
                    }

                    fusion.ingestHorizontalWorldAccel(
                        axMps2 = worldX,
                        ayMps2 = worldY,
                        rotationRateMag = rotMag,
                        uptime = uptimeSec
                    )
                    if (fusion.speedKmh >= 8.0 && rotMag < 2.8) {
                        if (smoothedLeanDeg < 0.0) {
                            maxLeftLeanDeg = max(maxLeftLeanDeg, -smoothedLeanDeg)
                        } else {
                            maxRightLeanDeg = max(maxRightLeanDeg, smoothedLeanDeg)
                        }
                    }
                }
                firstLog?.let { onLog?.invoke(it) }
            }

            Sensor.TYPE_PRESSURE -> {
                val pressureHpa = event.values.firstOrNull() ?: return
                if (!pressureHpa.isFinite() || pressureHpa !in 300f..1100f) return
                val uptimeSec = SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0
                val absBaroAlt = SensorManager.getAltitude(SensorManager.PRESSURE_STANDARD_ATMOSPHERE, pressureHpa).toDouble()
                if (!absBaroAlt.isFinite()) return
                synchronized(lock) {
                    if (pausedForBackground) return
                    val base = baroBaseAltitudeMeters ?: absBaroAlt.also { baroBaseAltitudeMeters = it }
                    val out = altitudeFilter.ingestBarometer(
                        relativeAltitudeMeters = absBaroAlt - base,
                        timestamp = uptimeSec
                    )
                    if (out.isValid && out.altitudeMeters.isFinite()) {
                        altitudeMeters = out.altitudeMeters
                        hasValidAltitude = true
                        altitudeSource = out.source
                    }
                }
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    override fun onLocationChanged(loc: Location) {
        if (pausedForBackground || !locationListening) return
        val acc = if (loc.hasAccuracy()) loc.accuracy.toDouble() else -1.0
        val point = loc.takeIf { it.latitude in -90.0..90.0 && it.longitude in -180.0..180.0 }
        val uptimeSec = SystemClock.elapsedRealtimeNanos() / 1e9
        val timestamp = loc.elapsedRealtimeNanos / 1e9
        val age = uptimeSec - timestamp
        val fixAgeSec = max(0.0, age)
        val context = gpsContext?.invoke(uptimeSec) ?: GpsContext()
        val systemMps = if (loc.hasSpeed()) loc.speed.toDouble() else null
        val speedAcc = if (loc.hasSpeedAccuracy()) loc.speedAccuracyMetersPerSecond.toDouble() else null
        val decision: GpsSpeedDecision
        val interval: Double?
        val step: Double?
        val signal: GnssSignal?
        var reportedSpeed: Double
        var diagLog: String? = null
        val recoveryLog: String?
        synchronized(lock) {
            if (pausedForBackground || !locationListening) return
            decision = speedMonitor.observe(point, timestamp, age, acc, systemMps, speedAcc, context)
            interval = speedMonitor.dtSec
            step = speedMonitor.stepM
            signal = gnssSignal
            fusion.expireGPSOnlySpeed(uptimeSec)
            reportedSpeed = fusion.speedKmh
            recoveryLog = watchdogState.recordLocationCallback(
                receivedAtUptime = uptimeSec,
                accuracyMeters = acc,
                fixAgeSeconds = fixAgeSec,
                consumeRecoveryLog = true
            )
            gpsAccuracyMeters = acc
            hasGpsFix = decision.reason != "invalid_fix"
            if (!hasGpsFix) {
                lastCourseAnchorLocation = null
                latestValidCoordinate = null
                latestGpsSample = null
                val invalidAlt = altitudeFilter.markGPSInvalid(uptimeSec)
                if (invalidAlt.isValid && invalidAlt.altitudeMeters.isFinite()) {
                    altitudeMeters = invalidAlt.altitudeMeters
                    hasValidAltitude = true
                    altitudeSource = invalidAlt.source
                } else {
                    hasValidAltitude = false
                    altitudeSource = RideAltitudeSource.UNKNOWN
                }
                if (uptimeSec - lastAccuracyDropLogUptime >= 10.0) {
                    lastAccuracyDropLogUptime = uptimeSec
                    diagLog = String.format(Locale.US, "丢弃低精度定位：acc=%.1fm fixAge=%.1fs", acc, fixAgeSec)
                }
                return@synchronized
            }
            if (tripStartedMs == null) tripStartedMs = System.currentTimeMillis()
            val measuredSpeedMps = decision.mps
            if (measuredSpeedMps != null) recordingSpeedTime = timestamp
            else if (decision.reason != "delta_wait") recordingSpeedTime = null
            if (measuredSpeedMps != null) {
                val courseDeg = if (loc.hasBearing()) loc.bearing.toDouble() else null
                val courseAccDeg = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && loc.hasBearingAccuracy()) {
                    loc.bearingAccuracyDegrees.toDouble()
                } else {
                    -1.0
                }
                fusion.ingestGPSSpeed(
                    gpsSpeedMps = measuredSpeedMps,
                    speedAccuracyMps = decision.accuracy ?: 1.0,
                    fixAgeSeconds = fixAgeSec,
                    uptime = uptimeSec,
                    courseDegrees = courseDeg,
                    courseAccuracyDeg = courseAccDeg
                )
            }

            val fusedKmh = fusion.speedKmh
            reportedSpeed = fusedKmh
            maxSpeedKmh = max(maxSpeedKmh, fusedKmh)
            val rawAlt = if (loc.hasAltitude()) loc.altitude else Double.NaN
            val vAcc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && loc.hasVerticalAccuracy()) {
                loc.verticalAccuracyMeters.toDouble()
            } else if (loc.hasAltitude()) {
                acc * 1.5
            } else {
                -1.0
            }
            val altOut = altitudeFilter.ingestGPS(
                altitudeMeters = rawAlt,
                verticalAccuracyMeters = vAcc,
                timestamp = uptimeSec
            )
            if (altOut.isValid && altOut.altitudeMeters.isFinite()) {
                altitudeMeters = altOut.altitudeMeters
                hasValidAltitude = true
                altitudeSource = altOut.source
            } else {
                hasValidAltitude = false
                altitudeSource = RideAltitudeSource.UNKNOWN
            }

            // Only emit a movement bearing when GNSS reports a valid, accurate bearing while actually moving,
            // falling back to verified displacement bearing (>= 4.5 m) so stale standstill 0° bearings never skew the map.
            val gnssSpeedMps = measuredSpeedMps ?: 0.0
            val bearingAccOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && loc.hasBearingAccuracy()) {
                loc.bearingAccuracyDegrees in 0f..45f
            } else {
                true
            }
            var reliableBearingDeg: Double? = null
            if (loc.hasBearing() && bearingAccOk && gnssSpeedMps >= 1.2) {
                reliableBearingDeg = loc.bearing.toDouble()
                if (acc <= 25.0) {
                    lastCourseAnchorLocation = loc
                }
            } else if (acc <= 25.0) {
                val anchor = lastCourseAnchorLocation
                if (anchor != null) {
                    val dt = (loc.elapsedRealtimeNanos - anchor.elapsedRealtimeNanos) / 1_000_000_000.0
                    if (dt < 0.0 || dt > 6.0) {
                        lastCourseAnchorLocation = loc
                    } else if (dt >= 0.4) {
                        val disp = loc.distanceTo(anchor).toDouble()
                        if (disp >= 4.5 && (disp / dt) >= 1.2) {
                            reliableBearingDeg = GeoCoordMath.initialBearingDeg(
                                from = NavigationGeoPoint(anchor.latitude, anchor.longitude),
                                to = NavigationGeoPoint(loc.latitude, loc.longitude)
                            )
                            lastCourseAnchorLocation = loc
                        }
                    }
                } else {
                    lastCourseAnchorLocation = loc
                }
            }
            if (reliableBearingDeg != null) {
                headingDegrees = reliableBearingDeg
            }

            tripDistanceMeters += speedMonitor.tripStepM
            latestValidCoordinate = LiveGpsCoordinate(
                latitude = loc.latitude,
                longitude = loc.longitude,
                accuracyMeters = acc,
                bearingDegrees = reliableBearingDeg,
                fixUptimeSec = max(0.0, uptimeSec - max(0.0, fixAgeSec))
            )
            latestGpsSample = LatestGpsSampleMetadata(
                sampleTimestampSec = timestamp,
                receivedUptimeSec = uptimeSec,
                initialFixAgeSec = fixAgeSec,
                speedKmh = measuredSpeedMps?.times(3.6),
                horizontalAccuracyMeters = acc,
                speedAccuracyMps = decision.accuracy,
                hasValidFix = true
            )

            if (uptimeSec - lastHistoryRecordedSec >= 0.4 || speedHistory.isEmpty()) {
                lastHistoryRecordedSec = uptimeSec
                speedHistory.add(fusedKmh)
                if (speedHistory.size > 60) speedHistory.removeAt(0)
            }

            val diag = fusion.diagnostics
            val isActive = fusedKmh >= 1.5 || (measuredSpeedMps ?: 0.0) >= 0.5 || abs(diag.lastForwardAccelMps2) >= 0.6
            if (uptimeSec - lastGpsDiagLogSec >= 2.0 && isActive) {
                lastGpsDiagLogSec = uptimeSec
                val rawText = measuredSpeedMps?.let { String.format(Locale.US, "%.1f", it * 3.6) } ?: "--"
                val curText = String.format(Locale.US, "%.1f", if (measuredSpeedMps != null) diag.preFusionKmh else fusedKmh)
                val targetText = if (measuredSpeedMps != null) String.format(Locale.US, "%.1f", diag.targetKmh) else "--"
                val deltaText = if (measuredSpeedMps != null) String.format(Locale.US, "%+.1f", diag.imuDeltaKmhOverTau) else "--"
                val zuptTag = if (diag.isStationaryLocked) " · ZUPT锁0" else ""
                diagLog = String.format(
                    Locale.US,
                    "GPS 采样：原始=%s | 当前=%s -> 目标=%s km/h (ΔIMU=%s, τ=%.1fs) | IMU=%.0fHz aFwd=%+.2fm/s² | 精度=±%.0fm 延迟=%.0fms%s",
                    rawText,
                    curText,
                    targetText,
                    deltaText,
                    diag.effectiveLagSec,
                    measuredImuHz,
                    diag.lastForwardAccelMps2,
                    acc,
                    fixAgeSec * 1000.0,
                    zuptTag
                )
            }
        }
        recoveryLog?.let { onLog?.invoke(it) }
        gpsDiagnostics.report(context, uptimeSec, age, interval, step, acc, systemMps, speedAcc,
            decision, reportedSpeed, signal)
        diagLog?.let { onLog?.invoke(it) }
    }

    @Deprecated("Deprecated in Android API 29")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    override fun onProviderEnabled(provider: String) {}
    override fun onProviderDisabled(provider: String) {}
}
