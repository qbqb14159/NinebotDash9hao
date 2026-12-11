// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.renderer.DashCanvas
import com.zyfzsi.ninebotdash.renderer.DashColor
import com.zyfzsi.ninebotdash.renderer.DashFontWeight
import com.zyfzsi.ninebotdash.renderer.DashLineCap
import com.zyfzsi.ninebotdash.renderer.DashLineJoin
import com.zyfzsi.ninebotdash.renderer.DashPath
import com.zyfzsi.ninebotdash.renderer.DashRect
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import com.zyfzsi.ninebotdash.renderer.DashTextAlign
import com.zyfzsi.ninebotdash.renderer.KeepoutAnchor
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.roundToInt

/**
 * Thread-safe global toggle for the universal real-time power waveform overlay.
 * Renders on top of every theme (current and future upstream themes) without
 * modifying any upstream theme source files.
 */
object GlobalPowerWaveformOverlay {
    @Volatile
    var isEnabled: Boolean = false
}

/**
 * Maintains a rolling ~15 s (60-point @ 4 Hz) power history and renders a compact,
 * light/dark-aware power waveform overlay card on any [DashCanvas].
 * Exact 1:1 port of iOS `PowerWaveformOverlayState`.
 */
class PowerWaveformOverlayState {
    private val lock = Any()
    private val samples = ArrayDeque<Double>(MAX_SAMPLES + 1)
    private var lastSampleTimestamp: Double? = null
    private var lastValidPowerTimestamp: Double? = null

    fun reset() {
        synchronized(lock) {
            samples.clear()
            lastSampleTimestamp = null
            lastValidPowerTimestamp = null
        }
    }

    val sampleCount: Int
        get() = synchronized(lock) { samples.size }

    /**
     * Ingests the current frame's power reading with 4 Hz throttling and returns
     * an immutable snapshot of the rolling waveform window.
     */
    fun ingest(powerWatts: Double?, atTimestampSec: Double): List<Double> {
        synchronized(lock) {
            if (powerWatts != null && powerWatts.isFinite()) {
                lastValidPowerTimestamp = atTimestampSec
                val last = lastSampleTimestamp
                if (last != null) {
                    if (atTimestampSec < last) {
                        // Clock jumped backward -> reset cleanly
                        samples.clear()
                        samples.addLast(powerWatts)
                        lastSampleTimestamp = atTimestampSec
                    } else if (atTimestampSec - last >= MIN_SAMPLE_INTERVAL_SEC) {
                        samples.addLast(powerWatts)
                        while (samples.size > MAX_SAMPLES) {
                            samples.removeFirst()
                        }
                        lastSampleTimestamp = atTimestampSec
                    }
                } else {
                    samples.addLast(powerWatts)
                    lastSampleTimestamp = atTimestampSec
                }
            } else {
                val lastValid = lastValidPowerTimestamp
                if (lastValid != null && atTimestampSec - lastValid >= STALE_RESET_SEC) {
                    samples.clear()
                    lastSampleTimestamp = null
                    lastValidPowerTimestamp = null
                }
            }
            return samples.toList()
        }
    }

    /**
     * Records the latest power sample and draws the overlay when [GlobalPowerWaveformOverlay.isEnabled].
     */
    fun recordAndDrawIfEnabled(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        energyMetrics: CustomEnergyMetrics? = null,
        isLightTheme: Boolean
    ) {
        if (!GlobalPowerWaveformOverlay.isEnabled) return
        val history = ingest(
            powerWatts = snapshot.vehiclePowerWatts,
            atTimestampSec = snapshot.timestampMs / 1000.0
        )
        draw(
            canvas = canvas,
            samples = history,
            currentPowerWatts = snapshot.vehiclePowerWatts,
            peakPowerWatts = snapshot.peakPowerWatts,
            peakRegenWatts = snapshot.peakRegenWatts,
            energyMetrics = energyMetrics,
            isLightTheme = isLightTheme
        )
    }

    companion object {
        const val MAX_SAMPLES = 60
        const val MIN_SAMPLE_INTERVAL_SEC = 0.25
        const val STALE_RESET_SEC = 4.0

        /**
         * Computes the responsive card rectangle (matches 604,282,230,100 on 848x480 5" screen)
         * while staying clear of the top status bar and Ninebot floating keepout box.
         */
        fun cardRect(screen: DashScreenProfile): DashRect {
            val w = max(320.0, screen.width)
            val h = max(240.0, screen.height)
            val cardW = min(230.0, max(168.0, round(w * 0.2712)))
            val cardH = min(100.0, max(78.0, round(h * 0.2083)))
            val marginRight = 14.0
            val x = max(12.0, w - cardW - marginRight)
            var y = round(h * 0.5875)
            val keepout = screen.floatingKeepout
            if (keepout != null &&
                screen.floatingAnchor == KeepoutAnchor.TOP_RIGHT &&
                y < keepout.maxY + 8.0
            ) {
                y = keepout.maxY + 8.0
            }
            val maxY = max(screen.topInset + 8.0, h - cardH - max(12.0, screen.bottomInset + 8.0))
            y = min(y, maxY)
            return DashRect(x = x, y = y, width = cardW, height = cardH)
        }

        fun draw(
            canvas: DashCanvas,
            samples: List<Double>,
            currentPowerWatts: Double?,
            peakPowerWatts: Double,
            peakRegenWatts: Double,
            energyMetrics: CustomEnergyMetrics? = null,
            isLightTheme: Boolean
        ) {
            val rect = cardRect(canvas.screen)

            // Palette tuned for crisp legibility in both daytime white mode and dark cockpit themes
            val surfaceFill = if (isLightTheme) {
                DashColor(r = 255.0, g = 255.0, b = 255.0, a = 0.90)
            } else {
                DashColor(r = 12.0, g = 16.0, b = 24.0, a = 0.84)
            }
            val surfaceStroke = if (isLightTheme) {
                DashColor(r = 185.0, g = 196.0, b = 212.0, a = 0.95)
            } else {
                DashColor(r = 86.0, g = 106.0, b = 136.0, a = 0.65)
            }
            val textMuted = if (isLightTheme) {
                DashColor(r = 84.0, g = 96.0, b = 114.0, a = 0.95)
            } else {
                DashColor(r = 168.0, g = 182.0, b = 204.0, a = 0.88)
            }
            val zeroLineColor = if (isLightTheme) {
                DashColor(r = 130.0, g = 144.0, b = 164.0, a = 0.55)
            } else {
                DashColor(r = 148.0, g = 164.0, b = 190.0, a = 0.45)
            }
            val accentOutput = if (isLightTheme) {
                DashColor(r = 0.0, g = 112.0, b = 243.0, a = 1.0)
            } else {
                DashColor(r = 56.0, g = 198.0, b = 255.0, a = 1.0)
            }
            val accentHigh = if (isLightTheme) {
                DashColor(r = 234.0, g = 88.0, b = 12.0, a = 1.0)
            } else {
                DashColor(r = 255.0, g = 112.0, b = 67.0, a = 1.0)
            }
            val accentRegen = if (isLightTheme) {
                DashColor(r = 16.0, g = 163.0, b = 96.0, a = 1.0)
            } else {
                DashColor(r = 52.0, g = 211.0, b = 153.0, a = 1.0)
            }

            val maxPosSample = samples.filter { it > 0.0 }.maxOrNull() ?: 0.0
            val maxNegSample = samples.filter { it < 0.0 }.maxOfOrNull { abs(it) } ?: 0.0
            val maxOutputW = max(1500.0, max(peakPowerWatts, maxPosSample) * 1.12)
            val maxRegenW = max(600.0, max(peakRegenWatts, maxNegSample) * 1.15)

            val hasPower = currentPowerWatts != null && currentPowerWatts.isFinite()
            val currentW = if (hasPower) currentPowerWatts!! else 0.0
            val isRegen = hasPower && currentW < -20.0
            val outputFrac = if (hasPower && currentW > 0.0) min(1.0, currentW / maxOutputW) else 0.0
            val valueColor = when {
                !hasPower -> textMuted
                isRegen -> accentRegen
                outputFrac > 0.78 -> accentHigh
                else -> accentOutput
            }
            val valueText = if (hasPower) "${currentW.roundToInt()}W" else "--W"

            canvas.save()
            canvas.drawSolidCard(rect = rect, fill = surfaceFill, stroke = surfaceStroke, radius = 12.0)

            // Header: when energyMetrics is supplied, show live power on the left and
            // compact "31 Wh/km · 剩 46 km" on the right without adding any extra screen footprint.
            if (energyMetrics != null) {
                canvas.drawText(
                    text = valueText,
                    x = rect.minX + 10.0,
                    y = rect.minY + 13.5,
                    size = 11.5,
                    weight = DashFontWeight.BOLD,
                    color = valueColor,
                    align = DashTextAlign.LEFT,
                    monoDigits = true
                )
                canvas.drawText(
                    text = energyMetrics.compactOverlayLabel,
                    x = rect.maxX - 10.0,
                    y = rect.minY + 13.5,
                    size = 9.5,
                    weight = DashFontWeight.SEMIBOLD,
                    color = textMuted,
                    align = DashTextAlign.RIGHT,
                    monoDigits = true
                )
            } else {
                canvas.drawText(
                    text = "实时功率波形",
                    x = rect.minX + 10.0,
                    y = rect.minY + 13.5,
                    size = 10.5,
                    weight = DashFontWeight.SEMIBOLD,
                    color = textMuted,
                    align = DashTextAlign.LEFT,
                    monoDigits = false
                )
                canvas.drawText(
                    text = valueText,
                    x = rect.maxX - 10.0,
                    y = rect.minY + 13.5,
                    size = 12.5,
                    weight = DashFontWeight.BOLD,
                    color = valueColor,
                    align = DashTextAlign.RIGHT,
                    monoDigits = true
                )
            }

            val plotRect = DashRect(
                x = rect.minX + 10.0,
                y = rect.minY + 26.0,
                width = rect.width - 20.0,
                height = rect.height - 34.0
            )
            val zeroY = plotRect.minY + plotRect.height * 0.72

            // Dashed zero baseline
            val zeroPath = DashPath().apply {
                moveTo(plotRect.minX, zeroY)
                lineTo(plotRect.maxX, zeroY)
            }
            canvas.strokePath(
                path = zeroPath,
                color = zeroLineColor,
                lineWidth = 1.0,
                cap = DashLineCap.BUTT,
                join = DashLineJoin.MITER,
                dash = listOf(3.0, 3.0)
            )

            if (samples.size >= 2) {
                val strokeColor = when {
                    isRegen -> accentRegen
                    outputFrac > 0.78 -> accentHigh
                    else -> accentOutput
                }
                val fillColor = DashColor(
                    r = strokeColor.r,
                    g = strokeColor.g,
                    b = strokeColor.b,
                    a = if (isLightTheme) 0.14 else 0.18
                )
                val linePath = DashPath()
                val areaPath = DashPath()
                val denom = (samples.size - 1).toDouble()
                samples.forEachIndexed { idx, rawW ->
                    val x = plotRect.minX + plotRect.width * idx.toDouble() / denom
                    val y = if (rawW >= 0.0) {
                        val frac = min(1.0, rawW / maxOutputW)
                        zeroY - frac * (zeroY - plotRect.minY)
                    } else {
                        val frac = min(1.0, abs(rawW) / maxRegenW)
                        zeroY + frac * (plotRect.maxY - zeroY)
                    }
                    if (idx == 0) {
                        linePath.moveTo(x, y)
                        areaPath.moveTo(x, zeroY)
                        areaPath.lineTo(x, y)
                    } else {
                        linePath.lineTo(x, y)
                        areaPath.lineTo(x, y)
                    }
                }
                areaPath.lineTo(plotRect.maxX, zeroY)
                areaPath.close()

                canvas.fillPath(path = areaPath, color = fillColor)
                canvas.strokePath(
                    path = linePath,
                    color = strokeColor,
                    lineWidth = 2.2,
                    cap = DashLineCap.ROUND,
                    join = DashLineJoin.ROUND,
                    dash = null
                )
            } else {
                canvas.drawText(
                    text = "等待功率采样...",
                    x = plotRect.midX,
                    y = plotRect.midY,
                    size = 10.5,
                    weight = DashFontWeight.MEDIUM,
                    color = textMuted,
                    align = DashTextAlign.CENTER,
                    monoDigits = false
                )
            }
            canvas.restore()
        }
    }
}
