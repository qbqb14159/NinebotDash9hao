// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.service

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.zyfzsi.ninebotdash.core.custom.ReconnectBackoffPolicy
import com.zyfzsi.ninebotdash.ui.MainActivity

/**
 * Foreground keep-alive service ensuring uninterrupted 848x480 H.264 UDP streaming,
 * 50 Hz IMU/GPS fusion, and V2 BLE polling while the phone screen is locked in a pocket.
 *
 * Android 14+ (`API 34+`) safe: dynamically passes only the `FOREGROUND_SERVICE_TYPE_*`
 * flags whose runtime permissions are currently granted.
 */
class DashboardForegroundService : Service() {

    /**
     * Unified foreground keep-alive demand reasons.
     * Foreground service lifecycle is bound to `isStreaming || navigationActive || vehicleRideActive`.
     */
    data class KeepAliveReasons(
        val isStreaming: Boolean = false,
        val navigationActive: Boolean = false,
        val vehicleRideActive: Boolean = false
    ) {
        val anyActive: Boolean
            get() = isStreaming || navigationActive || vehicleRideActive
    }

    /** Split lock policy so non-streaming riding/navigation keeps CPU WakeLock without wasting WifiLock. */
    data class PowerLockDecision(
        val holdWakeLock: Boolean,
        val holdWifiLock: Boolean
    )

    companion object {
        private const val CHANNEL_ID = "ninebotdash_streaming"
        private const val NOTIFICATION_ID = 5012
        const val ACTION_START = "com.zyfzsi.ninebotdash.action.START"
        const val ACTION_STOP = "com.zyfzsi.ninebotdash.action.STOP"
        const val ACTION_UPDATE = "com.zyfzsi.ninebotdash.action.UPDATE"
        const val EXTRA_STATUS_TEXT = "status_text"
        const val EXTRA_TITLE = "title_text"
        private const val EXTRA_START_TOKEN = "start_token"
        private const val EXTRA_SHOW_STOP_STREAMING = "show_stop_streaming"

        /**
         * Pure lifecycle gate: returns true iff keep-alive is enabled and at least one of
         * streaming, navigation, or active vehicle ride recording requires foreground protection.
         */
        fun shouldKeepForegroundService(
            keepAliveEnabled: Boolean,
            isStreaming: Boolean,
            navigationActive: Boolean,
            vehicleRideActive: Boolean
        ): Boolean = keepAliveEnabled && (isStreaming || navigationActive || vehicleRideActive)

        /**
         * Evaluates WakeLock and WifiLock retention independently:
         * - `WakeLock` stays held whenever navigation or vehicle ride recording is active (never
         *   released for missing 5013 streaming heartbeats), or while streaming with heartbeat / <60s grace.
         * - `WifiLock` is only held while streaming with heartbeat / <60s grace.
         */
        fun evaluatePowerLocks(
            reasons: KeepAliveReasons,
            hasStreamHeartbeat: Boolean,
            noHeartbeatElapsedMs: Long
        ): PowerLockDecision {
            val streamingLocksAllowed = reasons.isStreaming && (
                hasStreamHeartbeat || !ReconnectBackoffPolicy.shouldReleasePowerLocks(noHeartbeatElapsedMs)
            )
            val holdWakeLock = reasons.navigationActive || reasons.vehicleRideActive || streamingLocksAllowed
            val holdWifiLock = streamingLocksAllowed
            return PowerLockDecision(holdWakeLock = holdWakeLock, holdWifiLock = holdWifiLock)
        }

        /** Resolves user-facing notification (title, statusText) for the active keep-alive reason set. */
        fun notificationContent(
            reasons: KeepAliveReasons,
            dashboardModelTitle: String = "九号仪表"
        ): Pair<String, String> = when {
            reasons.isStreaming ->
                "NinebotDash 正在投屏到$dashboardModelTitle" to "后台锁屏运行中，正在向仪表投屏"
            reasons.navigationActive && reasons.vehicleRideActive ->
                "NinebotDash 正在后台骑行导航与记录" to "后台锁屏运行中，正在持续记录骑行并导航"
            reasons.navigationActive ->
                "NinebotDash 正在后台骑行导航" to "后台导航定位保持运行中"
            reasons.vehicleRideActive ->
                "NinebotDash 正在后台记录骑行" to "后台锁屏运行中，正在持续记录骑行数据"
            else ->
                "NinebotDash 后台保活运行中" to "后台运行中"
        }

        private val fgsStateLock = Any()
        private var nextStartToken: Long = 1L
        private val pendingStartTokens = LinkedHashSet<Long>()
        private var stopRequestedWhilePending: Boolean = false

        @Volatile
        private var activeInstance: DashboardForegroundService? = null

        @Volatile
        var lastStartedWithLocation: Boolean = false
            internal set

        fun isActiveOrPending(): Boolean = synchronized(fgsStateLock) {
            activeInstance != null || pendingStartTokens.isNotEmpty()
        }

        /**
         * 由 `DashboardRuntime` 在收到 5013 心跳状态更新时调用：
         * - 仅在纯投屏（无导航/无骑行记录）且连续 >= 60s 无心跳时释放 WakeLock；
         * - 连续 >= 60s 无心跳或非投屏时释放 WifiLock；
         * - 心跳恢复时按需重新获取。
         */
        fun onStreamHeartbeatState(hasHeartbeat: Boolean) {
            activeInstance?.handleHeartbeatState(hasHeartbeat)
        }

        /** 由 `DashboardRuntime` 在主动启动或重启推流时调用，立即恢复电源锁并重置无心跳计时。 */
        fun onStreamRestarted() {
            activeInstance?.handleStreamRestarted()
        }

        /**
         * 由 `DashboardRuntime` 在投屏/导航/车辆骑行状态变化时调用，实时同步保活锁策略
         * （例如途中停止投屏但骑行仍在记录：释放 WifiLock 但继续持有 WakeLock）。
         */
        fun onKeepAliveReasonsChanged(reasons: KeepAliveReasons) {
            activeInstance?.handleKeepAliveReasonsChanged(reasons)
        }

        /**
         * Returns ordered foreground-service type masks from strongest to safest fallback.
         * Never lets a `CONNECTED_DEVICE` SecurityException strip `LOCATION` when location
         * permission is granted.
         */
        fun foregroundServiceTypeCandidates(
            sdkInt: Int,
            hasLocationPermission: Boolean,
            hasConnectedDevicePermission: Boolean
        ): List<Int> {
            if (sdkInt < Build.VERSION_CODES.Q) return listOf(0)
            val candidates = ArrayList<Int>(4)
            if (hasConnectedDevicePermission && hasLocationPermission) {
                candidates.add(
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
                )
            }
            if (hasLocationPermission) {
                candidates.add(ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            }
            if (hasConnectedDevicePermission) {
                candidates.add(ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            }
            val finalFallback = if (sdkInt >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            } else {
                0
            }
            candidates.add(finalFallback)
            return candidates.distinct()
        }

        fun start(
            context: Context,
            title: String = "NinebotDash 正在投屏到九号 5 寸仪表",
            statusText: String? = null,
            showStopStreamingAction: Boolean = true
        ): Boolean {
            var failure: Throwable? = null
            val started = synchronized(fgsStateLock) {
                val token = nextStartToken++
                val intent = Intent(context, DashboardForegroundService::class.java).apply {
                    action = ACTION_START
                    putExtra(EXTRA_TITLE, title)
                    if (statusText != null) {
                        putExtra(EXTRA_STATUS_TEXT, statusText)
                    }
                    putExtra(EXTRA_SHOW_STOP_STREAMING, showStopStreamingAction)
                    putExtra(EXTRA_START_TOKEN, token)
                }
                stopRequestedWhilePending = false
                val result = runCatching {
                    ContextCompat.startForegroundService(context, intent)
                }
                if (result.isSuccess) {
                    pendingStartTokens.add(token)
                    true
                } else {
                    failure = result.exceptionOrNull()
                    if (pendingStartTokens.isEmpty()) stopRequestedWhilePending = false
                    false
                }
            }
            failure?.let { t ->
                runCatching {
                    DashboardRuntime.get(context).appendLog(
                        "⚠️ 启动前台保活服务失败（可能受系统后台启动限制）：${t.message ?: t.javaClass.simpleName}",
                        "SYS"
                    )
                }
            }
            return started
        }

        fun updateNotification(
            context: Context,
            statusText: String,
            title: String = "NinebotDash 正在投屏到九号仪表",
            showStopStreamingAction: Boolean = true
        ) {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            val active = runCatching {
                nm.activeNotifications.any { it.id == NOTIFICATION_ID }
            }.getOrDefault(false)
            if (active) {
                nm.notify(
                    NOTIFICATION_ID,
                    buildNotification(context, statusText, title, showStopStreamingAction)
                )
            }
        }

        fun stop(context: Context) {
            synchronized(fgsStateLock) {
                if (pendingStartTokens.isNotEmpty()) {
                    // A startForegroundService() call is in flight to the OS; let onStartCommand()
                    // fulfill startForeground() first and immediately tear down by startId so
                    // Android 8+ never throws ForegroundServiceDidNotStartInTimeException.
                    stopRequestedWhilePending = true
                } else {
                    stopRequestedWhilePending = false
                    runCatching {
                        context.stopService(Intent(context, DashboardForegroundService::class.java))
                    }
                }
            }
        }

        private fun buildNotification(
            context: Context,
            text: String,
            title: String = "NinebotDash 正在投屏到九号仪表",
            showStopStreamingAction: Boolean = true
        ): Notification {
            val openIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val openPending = PendingIntent.getActivity(
                context, 0, openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val builder = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setContentIntent(openPending)
                .setPriority(NotificationCompat.PRIORITY_LOW)

            if (showStopStreamingAction) {
                val stopIntent = Intent(context, DashboardForegroundService::class.java).apply {
                    action = ACTION_STOP
                }
                val stopPending = PendingIntent.getService(
                    context, 1, stopIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                builder.addAction(android.R.drawable.ic_media_pause, "停止投屏", stopPending)
            }

            return builder.build()
        }
    }

    private val powerLockGuard = Any()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var currentReasons: KeepAliveReasons = KeepAliveReasons()
    private var hasActiveHeartbeat: Boolean = false
    private var lastHeartbeatActiveElapsedMs: Long = 0L
    private var wakeLockReleasedForNoHeartbeat: Boolean = false
    private var wifiLockReleasedForNoHeartbeat: Boolean = false

    private val heartbeatPowerCheckRunnable = object : Runnable {
        override fun run() {
            evaluateNoHeartbeatPowerLocks()
            mainHandler.postDelayed(this, 5_000L)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                val runtime = DashboardRuntime.get(this)
                runtime.stopNinebotStreaming()
                if (!runtime.shouldKeepForegroundServiceAlive()) {
                    stopHeartbeatPowerWatchdog()
                    releaseLocks()
                    ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
                    stopSelf(startId)
                }
                return START_NOT_STICKY
            }

            else -> {
                if (intent == null) {
                    stopSelf(startId)
                    return START_NOT_STICKY
                }
                val runtime = DashboardRuntime.get(this)
                val reasons = runtime.currentKeepAliveReasons()
                val defaultContent = notificationContent(
                    reasons = reasons,
                    dashboardModelTitle = runtime.uiState.value.dashboardModel.shortActionTitle
                )
                val title = intent.getStringExtra(EXTRA_TITLE) ?: defaultContent.first
                val statusText = intent.getStringExtra(EXTRA_STATUS_TEXT) ?: defaultContent.second
                val showStopAction = intent.getBooleanExtra(EXTRA_SHOW_STOP_STREAMING, reasons.isStreaming)
                val startToken = intent.getLongExtra(EXTRA_START_TOKEN, 0L)
                startForegroundSafe(buildNotification(this, statusText, title, showStopAction))
                val shouldStopNow = synchronized(fgsStateLock) {
                    if (startToken != 0L) {
                        pendingStartTokens.remove(startToken)
                    }
                    val deferredStop = stopRequestedWhilePending
                    if (pendingStartTokens.isEmpty()) {
                        stopRequestedWhilePending = false
                    }
                    deferredStop || !runtime.shouldKeepForegroundServiceAlive()
                }
                if (shouldStopNow) {
                    // Always stop only after startForegroundSafe() has satisfied Android O+ FGS contract,
                    // using stopSelf(startId) so a newer concurrent start command is never cancelled.
                    stopHeartbeatPowerWatchdog()
                    releaseLocks()
                    ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
                    stopSelf(startId)
                    return START_NOT_STICKY
                }
                activeInstance = this
                synchronized(powerLockGuard) {
                    currentReasons = reasons
                    hasActiveHeartbeat = false
                    lastHeartbeatActiveElapsedMs = SystemClock.elapsedRealtime()
                    wakeLockReleasedForNoHeartbeat = false
                    wifiLockReleasedForNoHeartbeat = false
                    applyPowerLocksLocked(
                        evaluatePowerLocks(
                            reasons = currentReasons,
                            hasStreamHeartbeat = hasActiveHeartbeat,
                            noHeartbeatElapsedMs = 0L
                        )
                    )
                }
                startHeartbeatPowerWatchdog()
                return START_NOT_STICKY
            }
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Best-effort bounded & deduplicated draft flush when the user swipes the task from Recents.
        // Android platform limitation: SIGKILL, system Settings "Force Stop", LMK process kill,
        // or sudden power loss will NOT invoke onTaskRemoved() or onDestroy(); those scenarios are
        // covered by periodic incremental draft flushes, Activity onPause/onStop flushes, and
        // cold-start crash recovery.
        runCatching {
            com.zyfzsi.ninebotdash.custom.CustomFeatureStore.get(applicationContext)
                .flushActiveTripDraftForLifecycleExit()
        }
        runCatching {
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.flushSync(timeoutMs = 200L)
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        // Best-effort bounded & deduplicated draft flush during graceful service teardown.
        // Coalesces with onPause/onStop/onTaskRemoved so rapid lifecycle callbacks do not stack waits.
        // Note: SIGKILL / Force Stop / LMK kill / power loss bypass onDestroy() and rely on
        // periodic draft flush + cold-start crash recovery.
        runCatching {
            com.zyfzsi.ninebotdash.custom.CustomFeatureStore.get(applicationContext)
                .flushActiveTripDraftForLifecycleExit()
        }
        runCatching {
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.flushSync(timeoutMs = 200L)
        }
        // Never wipe companion pendingStartTokens here: an older dying service instance must not
        // clear tokens belonging to a newly scheduled startForegroundService() call.
        if (activeInstance === this) {
            activeInstance = null
        }
        stopHeartbeatPowerWatchdog()
        lastStartedWithLocation = false
        releaseLocks()
        super.onDestroy()
    }

    private fun hasConnectedDeviceFgsPermission(): Boolean {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CHANGE_WIFI_STATE) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return true
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.BLUETOOTH_CONNECT) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return true
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.NEARBY_WIFI_DEVICES) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return true
        }
        return false
    }

    private fun startForegroundSafe(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val hasLoc = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED ||
                ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
            val hasConnectedDev = hasConnectedDeviceFgsPermission()
            val candidates = foregroundServiceTypeCandidates(
                sdkInt = Build.VERSION.SDK_INT,
                hasLocationPermission = hasLoc,
                hasConnectedDevicePermission = hasConnectedDev
            )
            var lastError: SecurityException? = null
            for (fgsType in candidates) {
                try {
                    ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, fgsType)
                    val wantsLocation = hasLoc
                    val gotLocation = (fgsType and ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION) != 0
                    lastStartedWithLocation = gotLocation
                    if (wantsLocation && !gotLocation && lastError != null) {
                        runCatching {
                            DashboardRuntime.get(this).appendLog(
                                "⚠️ 后台启动定位前台服务受系统限制，已降级保活；请在设置中将「后台定位权限」设为「始终允许」以防止锁屏 GPS 中断",
                                "GPS"
                            )
                        }
                    }
                    return
                } catch (e: SecurityException) {
                    lastError = e
                }
            }
            // Ultimate safety net if all typed candidates fail on a heavily customized OEM ROM
            lastStartedWithLocation = false
            startForeground(NOTIFICATION_ID, notification)
        } else {
            lastStartedWithLocation = true
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun startHeartbeatPowerWatchdog() {
        mainHandler.removeCallbacks(heartbeatPowerCheckRunnable)
        mainHandler.postDelayed(heartbeatPowerCheckRunnable, 5_000L)
    }

    private fun stopHeartbeatPowerWatchdog() {
        mainHandler.removeCallbacks(heartbeatPowerCheckRunnable)
    }

    private fun handleHeartbeatState(hasHeartbeat: Boolean) {
        var reacquiredLog: String? = null
        var releasedLog: String? = null
        val nowMs = SystemClock.elapsedRealtime()
        synchronized(powerLockGuard) {
            if (hasHeartbeat) {
                hasActiveHeartbeat = true
                lastHeartbeatActiveElapsedMs = nowMs
                val decision = evaluatePowerLocks(currentReasons, hasStreamHeartbeat = true, noHeartbeatElapsedMs = 0L)
                val hadReleasedAny = wakeLockReleasedForNoHeartbeat || wifiLockReleasedForNoHeartbeat
                applyPowerLocksLocked(decision)
                wakeLockReleasedForNoHeartbeat = false
                wifiLockReleasedForNoHeartbeat = false
                if (hadReleasedAny && (decision.holdWakeLock || decision.holdWifiLock)) {
                    reacquiredLog = "5013 心跳已恢复，已重新获取投屏电源锁"
                }
            } else {
                hasActiveHeartbeat = false
                val elapsedMs = (nowMs - lastHeartbeatActiveElapsedMs).coerceAtLeast(0L)
                val decision = evaluatePowerLocks(currentReasons, hasStreamHeartbeat = false, noHeartbeatElapsedMs = elapsedMs)
                val prevWakeHeld = wakeLock != null
                val prevWifiHeld = wifiLock != null
                applyPowerLocksLocked(decision)
                val releasedWake = prevWakeHeld && !decision.holdWakeLock
                val releasedWifi = prevWifiHeld && !decision.holdWifiLock
                if (releasedWake) wakeLockReleasedForNoHeartbeat = true
                if (releasedWifi) wifiLockReleasedForNoHeartbeat = true
                if (currentReasons.isStreaming && (releasedWake || releasedWifi)) {
                    val sec = ReconnectBackoffPolicy.WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS / 1_000L
                    releasedLog = when {
                        releasedWake && releasedWifi ->
                            "连续 ${sec}s 未收到 5013 心跳，已自动释放 WakeLock / WifiLock 以降低功耗"
                        releasedWifi ->
                            "连续 ${sec}s 未收到 5013 心跳，已自动释放 WifiLock（骑行/导航仍保持 WakeLock）"
                        else ->
                            "连续 ${sec}s 未收到 5013 心跳，已自动释放 WakeLock"
                    }
                }
            }
        }
        reacquiredLog?.let { msg ->
            runCatching { DashboardRuntime.get(this).appendLog(msg, "SYS") }
        }
        releasedLog?.let { msg ->
            runCatching { DashboardRuntime.get(this).appendLog(msg, "SYS") }
        }
    }

    private fun handleStreamRestarted() {
        var reacquired = false
        synchronized(powerLockGuard) {
            currentReasons = currentReasons.copy(isStreaming = true)
            hasActiveHeartbeat = false
            lastHeartbeatActiveElapsedMs = SystemClock.elapsedRealtime()
            val hadReleased = wakeLockReleasedForNoHeartbeat || wifiLockReleasedForNoHeartbeat
            val decision = evaluatePowerLocks(currentReasons, hasStreamHeartbeat = false, noHeartbeatElapsedMs = 0L)
            applyPowerLocksLocked(decision)
            reacquired = hadReleased
            wakeLockReleasedForNoHeartbeat = false
            wifiLockReleasedForNoHeartbeat = false
        }
        if (reacquired) {
            runCatching {
                DashboardRuntime.get(this).appendLog("主动重启推流，已重新获取 WakeLock / WifiLock", "SYS")
            }
        }
    }

    private fun handleKeepAliveReasonsChanged(reasons: KeepAliveReasons) {
        val nowMs = SystemClock.elapsedRealtime()
        synchronized(powerLockGuard) {
            val wasStreaming = currentReasons.isStreaming
            currentReasons = reasons
            if (reasons.isStreaming && !wasStreaming) {
                hasActiveHeartbeat = false
                lastHeartbeatActiveElapsedMs = nowMs
                wakeLockReleasedForNoHeartbeat = false
                wifiLockReleasedForNoHeartbeat = false
            }
            val elapsedMs = if (hasActiveHeartbeat) 0L else (nowMs - lastHeartbeatActiveElapsedMs).coerceAtLeast(0L)
            val decision = evaluatePowerLocks(currentReasons, hasActiveHeartbeat, elapsedMs)
            applyPowerLocksLocked(decision)
            if (decision.holdWakeLock) wakeLockReleasedForNoHeartbeat = false
            if (decision.holdWifiLock) wifiLockReleasedForNoHeartbeat = false
        }
    }

    private fun evaluateNoHeartbeatPowerLocks() {
        var releasedLog: String? = null
        val nowMs = SystemClock.elapsedRealtime()
        synchronized(powerLockGuard) {
            val elapsedMs = if (hasActiveHeartbeat) 0L else (nowMs - lastHeartbeatActiveElapsedMs).coerceAtLeast(0L)
            val decision = evaluatePowerLocks(currentReasons, hasActiveHeartbeat, elapsedMs)
            val prevWakeHeld = wakeLock != null
            val prevWifiHeld = wifiLock != null
            applyPowerLocksLocked(decision)
            val releasedWake = prevWakeHeld && !decision.holdWakeLock && !wakeLockReleasedForNoHeartbeat
            val releasedWifi = prevWifiHeld && !decision.holdWifiLock && !wifiLockReleasedForNoHeartbeat
            if (releasedWake) wakeLockReleasedForNoHeartbeat = true
            if (releasedWifi) wifiLockReleasedForNoHeartbeat = true
            if (currentReasons.isStreaming && (releasedWake || releasedWifi)) {
                val sec = ReconnectBackoffPolicy.WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS / 1_000L
                releasedLog = when {
                    releasedWake && releasedWifi ->
                        "连续 ${sec}s 未收到 5013 心跳，已自动释放 WakeLock / WifiLock 以降低功耗"
                    releasedWifi ->
                        "连续 ${sec}s 未收到 5013 心跳，已自动释放 WifiLock（骑行/导航仍保持 WakeLock）"
                    else ->
                        "连续 ${sec}s 未收到 5013 心跳，已自动释放 WakeLock"
                }
            }
        }
        releasedLog?.let { msg ->
            runCatching { DashboardRuntime.get(this).appendLog(msg, "SYS") }
        }
    }

    private fun applyPowerLocksLocked(decision: PowerLockDecision) {
        if (decision.holdWakeLock) {
            acquireWakeLockLocked()
        } else {
            releaseWakeLockLocked()
        }
        if (decision.holdWifiLock) {
            acquireWifiLockLocked()
        } else {
            releaseWifiLockLocked()
        }
    }

    private fun acquireWakeLockLocked() {
        if (wakeLock == null) {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
            wakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "NinebotDash::StreamWakeLock")?.apply {
                setReferenceCounted(false)
                runCatching { acquire(6 * 60 * 60 * 1000L) } // 6h safety cap
            }
        }
    }

    private fun acquireWifiLockLocked() {
        if (wifiLock == null) {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                @Suppress("DEPRECATION")
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wm?.createWifiLock(mode, "NinebotDash::WifiLowLatencyLock")?.apply {
                setReferenceCounted(false)
                runCatching { acquire() }
            }
        }
    }

    private fun releaseWakeLockLocked() {
        runCatching { wakeLock?.takeIf { it.isHeld }?.release() }
        wakeLock = null
    }

    private fun releaseWifiLockLocked() {
        runCatching { wifiLock?.takeIf { it.isHeld }?.release() }
        wifiLock = null
    }

    private fun releaseLocks() {
        synchronized(powerLockGuard) {
            releaseLocksLocked()
            wakeLockReleasedForNoHeartbeat = false
            wifiLockReleasedForNoHeartbeat = false
        }
    }

    private fun releaseLocksLocked() {
        releaseWakeLockLocked()
        releaseWifiLockLocked()
    }

    private fun ensureChannel() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) == null) {
            val ch = NotificationChannel(
                CHANNEL_ID,
                "仪表投屏后台保活",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "保持锁屏或后台期间九号仪表投屏稳定运行"
                setShowBadge(false)
            }
            nm.createNotificationChannel(ch)
        }
    }
}
