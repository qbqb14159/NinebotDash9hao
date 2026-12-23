// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.navigation

/**
 * Decouples active navigation computation (GPS fix consumption, off-route detection & reroute
 * trigger, arrival detection, voice guidance, and HUD state progression) from video frame
 * rendering.
 *
 * Production contract (P1-01):
 * - When video rendering is active (`RENDER_ATTACHED`), `DashboardRuntime.tickRender()` drives
 *   this coordinator with map tile resolution enabled.
 * - When video rendering is paused (`BACKGROUND_LOW_FREQ`, e.g. screen locked before vehicle
 *   unlock/auto-cast, or mid-ride stream disconnect), `DashboardRuntime.tickLiveTelemetry()`
 *   drives this coordinator at low frequency (1 Hz) with zero Canvas/tile rendering.
 * - Both paths share a single synchronized monotonic GPS fix watermark (`lastConsumedFixUptime`)
 *   so resuming rendering after background compute NEVER double-consumes the same GPS fix.
 */
class DecoupledNavigationDriver(
    private val navEngine: CyclingNavigationEngine,
    private val onDiagnosticLog: ((String) -> Unit)? = null
) {
    enum class ComputeMode(val label: String) {
        RENDER_ATTACHED("渲染通道"),
        BACKGROUND_LOW_FREQ("1Hz 后台独立驱动")
    }

    data class StepInput(
        val mode: ComputeMode,
        val wgs84Point: NavigationGeoPoint?,
        val gpsAccuracyMeters: Double,
        val headingDegrees: Double,
        val speedKmh: Double,
        val uptimeSec: Double,
        val tileZoom: Int,
        val fixUptimeSec: Double?,
        val simpleMode: Boolean,
        val hasValidCourse: Boolean,
        val northUp: Boolean,
        val activeSessionId: Long
    )

    data class StepResult(
        val updateOutput: CyclingNavigationEngine.UpdateOutput,
        val consumedFreshFix: Boolean,
        val duplicateFixSkipped: Boolean,
        val arrived: Boolean,
        val rerouteOriginGcj: NavigationGeoPoint?,
        val shouldPublishHud: Boolean,
        val remainingWaypoints: List<NavigationWaypoint>
    )

    data class DiagnosticsSnapshot(
        val activeMode: ComputeMode?,
        val lastConsumedFixUptimeSec: Double,
        val consumedFreshFixCount: Long,
        val duplicateFixSkipCount: Long,
        val backgroundComputeTicks: Long,
        val renderComputeTicks: Long
    )

    companion object {
        const val FIX_DEDUP_EPSILON_SEC: Double = 1e-4
        const val HUD_PUBLISH_INTERVAL_SEC: Double = 0.6
        const val DIAG_LOG_MIN_INTERVAL_SEC: Double = 15.0
    }

    private val lock = Any()
    private var activeMode: ComputeMode? = null
    private var lastConsumedFixUptime: Double = Double.NEGATIVE_INFINITY
    private var lastReportedNavStatus: NavigationStatus? = null
    private var lastReportedNavUptime: Double = 0.0
    private var lastDiagReason: String? = null
    private var lastDiagLogUptime: Double = Double.NEGATIVE_INFINITY
    private var suppressedDiagCount: Long = 0L

    private var consumedFreshFixCount: Long = 0L
    private var duplicateFixSkipCount: Long = 0L
    private var backgroundComputeTicks: Long = 0L
    private var renderComputeTicks: Long = 0L

    fun diagnostics(): DiagnosticsSnapshot = synchronized(lock) {
        DiagnosticsSnapshot(
            activeMode = activeMode,
            lastConsumedFixUptimeSec = lastConsumedFixUptime,
            consumedFreshFixCount = consumedFreshFixCount,
            duplicateFixSkipCount = duplicateFixSkipCount,
            backgroundComputeTicks = backgroundComputeTicks,
            renderComputeTicks = renderComputeTicks
        )
    }

    fun resetSessionState() {
        synchronized(lock) {
            lastConsumedFixUptime = Double.NEGATIVE_INFINITY
            lastReportedNavStatus = null
            lastReportedNavUptime = 0.0
            lastDiagReason = null
            lastDiagLogUptime = Double.NEGATIVE_INFINITY
            suppressedDiagCount = 0L
        }
    }

    fun markArrivedReported(uptimeSec: Double) {
        synchronized(lock) {
            lastReportedNavStatus = NavigationStatus.IDLE
            lastReportedNavUptime = uptimeSec
        }
    }

    /**
     * Executes one synchronized navigation computation tick.
     * In [ComputeMode.BACKGROUND_LOW_FREQ], [resolveTileAlignment] is never invoked so no map
     * tiles or Canvas bitmaps are touched while video rendering is paused.
     */
    fun step(
        input: StepInput,
        resolveTileAlignment: (NavigationTileQuery) -> NavigationTileAlignment? = { null }
    ): StepResult {
        var modeTransitionLog: String? = null
        var periodicDiagLog: String? = null

        val result = synchronized(lock) {
            val prevMode = activeMode
            if (prevMode != input.mode) {
                activeMode = input.mode
                modeTransitionLog = when {
                    prevMode == null && input.mode == ComputeMode.BACKGROUND_LOW_FREQ ->
                        "渲染已暂停，导航计算启动 1Hz 后台独立驱动（不空跑视频帧渲染）"
                    prevMode == ComputeMode.RENDER_ATTACHED && input.mode == ComputeMode.BACKGROUND_LOW_FREQ ->
                        "渲染暂停/断屏，导航计算已无缝切换至 1Hz 后台独立驱动（持续推进偏航与语音引导）"
                    prevMode == ComputeMode.BACKGROUND_LOW_FREQ && input.mode == ComputeMode.RENDER_ATTACHED ->
                        "视频渲染已恢复，导航计算无缝切回渲染通道（单调时间戳去重，累计后台推进=${backgroundComputeTicks}次）"
                    else -> null
                }
            }

            if (input.mode == ComputeMode.BACKGROUND_LOW_FREQ) {
                backgroundComputeTicks += 1L
            } else {
                renderComputeTicks += 1L
            }

            val fixUptime = input.fixUptimeSec
            val isDuplicateFix: Boolean
            val consumedFreshFix: Boolean
            if (input.wgs84Point != null && fixUptime != null && fixUptime.isFinite()) {
                if (fixUptime > lastConsumedFixUptime + FIX_DEDUP_EPSILON_SEC) {
                    lastConsumedFixUptime = fixUptime
                    consumedFreshFixCount += 1L
                    consumedFreshFix = true
                    isDuplicateFix = false
                } else {
                    duplicateFixSkipCount += 1L
                    consumedFreshFix = false
                    isDuplicateFix = true
                }
            } else {
                consumedFreshFix = input.wgs84Point != null && fixUptime == null
                isDuplicateFix = false
            }

            val effectiveTileResolver: (NavigationTileQuery) -> NavigationTileAlignment? =
                if (input.mode == ComputeMode.BACKGROUND_LOW_FREQ) {
                    { null }
                } else {
                    resolveTileAlignment
                }

            val navOut = navEngine.update(
                wgs84Point = input.wgs84Point,
                gpsAccuracyMeters = input.gpsAccuracyMeters,
                headingDegrees = input.headingDegrees,
                speedKmh = input.speedKmh,
                uptime = input.uptimeSec,
                tileZoom = input.tileZoom,
                fixUptime = fixUptime,
                simpleMode = input.simpleMode,
                hasValidCourse = input.hasValidCourse,
                northUp = input.northUp,
                resolveTileAlignment = effectiveTileResolver
            )

            if (input.mode == ComputeMode.BACKGROUND_LOW_FREQ) {
                val diagReason: String? = when {
                    input.wgs84Point == null -> "bg_nav_no_gps_fix"
                    isDuplicateFix -> "bg_nav_duplicate_fix"
                    else -> null
                }
                if (diagReason != null) {
                    periodicDiagLog = buildRateLimitedDiagLocked(
                        reason = diagReason,
                        now = input.uptimeSec,
                        detail = when (diagReason) {
                            "bg_nav_no_gps_fix" -> "后台导航 1Hz 驱动运行中，暂未收到有效 GPS 定位点"
                            else -> "后台导航 1Hz 驱动跳过重复时间戳定位（已拦截重复消费=${duplicateFixSkipCount}次）"
                        }
                    )
                } else if (lastDiagReason != null) {
                    val recovered = lastDiagReason
                    val suppressed = suppressedDiagCount
                    lastDiagReason = null
                    suppressedDiagCount = 0L
                    lastDiagLogUptime = input.uptimeSec
                    periodicDiagLog = "后台导航定位恢复正常消费（此前状态=$recovered，期间限频折叠=${suppressed}次）"
                }
            }

            val arrived = navOut.hudState.status == NavigationStatus.ARRIVED
            val rerouteGcj = if (!arrived && navOut.shouldRequestReroute) navOut.currentGcj02 else null
            val shouldPublishHud = !arrived && (
                lastReportedNavStatus != navOut.hudState.status ||
                    (input.uptimeSec - lastReportedNavUptime) >= HUD_PUBLISH_INTERVAL_SEC
                )
            if (shouldPublishHud) {
                lastReportedNavStatus = navOut.hudState.status
                lastReportedNavUptime = input.uptimeSec
            }
            val remainingWaypoints = if (shouldPublishHud) navEngine.remainingWaypoints else emptyList()

            StepResult(
                updateOutput = navOut,
                consumedFreshFix = consumedFreshFix,
                duplicateFixSkipped = isDuplicateFix,
                arrived = arrived,
                rerouteOriginGcj = rerouteGcj,
                shouldPublishHud = shouldPublishHud,
                remainingWaypoints = remainingWaypoints
            )
        }

        modeTransitionLog?.let { onDiagnosticLog?.invoke(it) }
        periodicDiagLog?.let { onDiagnosticLog?.invoke(it) }
        return result
    }

    private fun buildRateLimitedDiagLocked(reason: String, now: Double, detail: String): String? {
        val reasonChanged = lastDiagReason != reason
        if (reasonChanged || (now - lastDiagLogUptime) >= DIAG_LOG_MIN_INTERVAL_SEC) {
            val suppressed = suppressedDiagCount
            lastDiagReason = reason
            lastDiagLogUptime = now
            suppressedDiagCount = 0L
            return if (!reasonChanged && suppressed > 0L) {
                "$detail（近15s折叠=${suppressed}次）"
            } else {
                detail
            }
        }
        suppressedDiagCount += 1L
        return null
    }
}
