// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Thread-safe global toggle for the universal real-time power waveform overlay.
/// Renders on top of every theme (current and future upstream themes) without
/// modifying any upstream theme source files.
public enum GlobalPowerWaveformOverlay {
    private static let lock = NSLock()
    private static var _isEnabled: Bool = false

    public static var isEnabled: Bool {
        get { lock.withLock { _isEnabled } }
        set { lock.withLock { _isEnabled = newValue } }
    }
}

/// Maintains a rolling ~15 s (60-point @ 4 Hz) power history and renders a compact,
/// light/dark-aware power waveform overlay card on any `DashCanvas`.
public final class PowerWaveformOverlayState: @unchecked Sendable {
    public static let maxSamples = 60
    public static let minSampleIntervalSec: TimeInterval = 0.25
    public static let staleResetSec: TimeInterval = 4.0

    private let lock = NSLock()
    private var samples: [Double] = []
    private var lastSampleTimestamp: TimeInterval?
    private var lastValidPowerTimestamp: TimeInterval?

    public init() {}

    public func reset() {
        lock.withLock {
            samples.removeAll(keepingCapacity: false)
            lastSampleTimestamp = nil
            lastValidPowerTimestamp = nil
        }
    }

    public var sampleCount: Int {
        lock.withLock { samples.count }
    }

    /// Ingests the current frame's power reading with 4 Hz throttling and returns
    /// an immutable snapshot of the rolling waveform window.
    public func ingest(powerWatts: Double?, at timestamp: TimeInterval) -> [Double] {
        lock.withLock {
            if let raw = powerWatts, raw.isFinite {
                lastValidPowerTimestamp = timestamp
                if let last = lastSampleTimestamp {
                    if timestamp < last {
                        // Clock jumped backward (e.g. simulator restart) -> reset cleanly
                        samples.removeAll(keepingCapacity: true)
                        samples.append(raw)
                        lastSampleTimestamp = timestamp
                    } else if timestamp - last >= Self.minSampleIntervalSec {
                        samples.append(raw)
                        if samples.count > Self.maxSamples {
                            samples.removeFirst(samples.count - Self.maxSamples)
                        }
                        lastSampleTimestamp = timestamp
                    }
                } else {
                    samples.append(raw)
                    lastSampleTimestamp = timestamp
                }
            } else if let lastValid = lastValidPowerTimestamp, timestamp - lastValid >= Self.staleResetSec {
                samples.removeAll(keepingCapacity: false)
                lastSampleTimestamp = nil
                lastValidPowerTimestamp = nil
            }
            return samples
        }
    }

    /// Computes the responsive card rectangle (matches 604,282,230,100 on 848x480 5" screen)
    /// while staying clear of the top status bar and Ninebot floating keepout box.
    public static func cardRect(for screen: DashScreenProfile) -> DashRect {
        let w = max(320.0, screen.width)
        let h = max(240.0, screen.height)
        let cardW = min(230.0, max(168.0, (w * 0.2712).rounded()))
        let cardH = min(100.0, max(78.0, (h * 0.2083).rounded()))
        let marginRight = 14.0
        let x = max(12.0, w - cardW - marginRight)
        var y = (h * 0.5875).rounded()
        if let keepout = screen.floatingKeepout,
           screen.floatingAnchor == .topRight,
           y < keepout.maxY + 8.0 {
            y = keepout.maxY + 8.0
        }
        let maxY = max(screen.topInset + 8.0, h - cardH - max(12.0, screen.bottomInset + 8.0))
        y = min(y, maxY)
        return DashRect(x: x, y: y, width: cardW, height: cardH)
    }

    /// Records the latest power sample and draws the overlay when `GlobalPowerWaveformOverlay.isEnabled`.
    public func recordAndDrawIfEnabled(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        energyMetrics: CustomEnergyMetrics? = nil,
        isLightTheme: Bool
    ) {
        guard GlobalPowerWaveformOverlay.isEnabled else { return }
        let history = ingest(
            powerWatts: snapshot.vehiclePowerWatts,
            at: snapshot.timestamp.timeIntervalSince1970
        )
        Self.draw(
            canvas: canvas,
            samples: history,
            currentPowerWatts: snapshot.vehiclePowerWatts,
            peakPowerWatts: snapshot.peakPowerWatts,
            peakRegenWatts: snapshot.peakRegenWatts,
            energyMetrics: energyMetrics,
            isLightTheme: isLightTheme
        )
    }

    public static func draw(
        canvas: DashCanvas,
        samples: [Double],
        currentPowerWatts: Double?,
        peakPowerWatts: Double,
        peakRegenWatts: Double,
        energyMetrics: CustomEnergyMetrics? = nil,
        isLightTheme: Bool
    ) {
        let rect = cardRect(for: canvas.screen)

        // Palette tuned for crisp legibility in both daytime white mode and dark cockpit themes
        let surfaceFill = isLightTheme
            ? DashColor(r: 255, g: 255, b: 255, a: 0.90)
            : DashColor(r: 12, g: 16, b: 24, a: 0.84)
        let surfaceStroke = isLightTheme
            ? DashColor(r: 185, g: 196, b: 212, a: 0.95)
            : DashColor(r: 86, g: 106, b: 136, a: 0.65)
        let textMuted = isLightTheme
            ? DashColor(r: 84, g: 96, b: 114, a: 0.95)
            : DashColor(r: 168, g: 182, b: 204, a: 0.88)
        let zeroLineColor = isLightTheme
            ? DashColor(r: 130, g: 144, b: 164, a: 0.55)
            : DashColor(r: 148, g: 164, b: 190, a: 0.45)
        let accentOutput = isLightTheme
            ? DashColor(r: 0, g: 112, b: 243, a: 1.0)
            : DashColor(r: 56, g: 198, b: 255, a: 1.0)
        let accentHigh = isLightTheme
            ? DashColor(r: 234, g: 88, b: 12, a: 1.0)
            : DashColor(r: 255, g: 112, b: 67, a: 1.0)
        let accentRegen = isLightTheme
            ? DashColor(r: 16, g: 163, b: 96, a: 1.0)
            : DashColor(r: 52, g: 211, b: 153, a: 1.0)

        let maxPosSample = samples.filter { $0 > 0 }.max() ?? 0.0
        let maxNegSample = samples.filter { $0 < 0 }.map { abs($0) }.max() ?? 0.0
        let maxOutputW = max(1500.0, max(peakPowerWatts, maxPosSample) * 1.12)
        let maxRegenW = max(600.0, max(peakRegenWatts, maxNegSample) * 1.15)

        let hasPower = currentPowerWatts != nil && (currentPowerWatts?.isFinite == true)
        let currentW = hasPower ? (currentPowerWatts ?? 0.0) : 0.0
        let isRegen = hasPower && currentW < -20.0
        let outputFrac = hasPower && currentW > 0 ? min(1.0, currentW / maxOutputW) : 0.0
        let valueColor: DashColor = !hasPower
            ? textMuted
            : (isRegen ? accentRegen : (outputFrac > 0.78 ? accentHigh : accentOutput))
        let valueText: String = hasPower ? "\(Int(currentW.rounded()))W" : "--W"

        canvas.save()
        canvas.drawSolidCard(rect: rect, fill: surfaceFill, stroke: surfaceStroke, radius: 12.0)

        // Header: when energyMetrics is supplied, show live power on the left and
        // compact "31 Wh/km · 剩 46 km" on the right without adding any extra screen footprint.
        if let metrics = energyMetrics {
            canvas.drawText(
                text: valueText,
                x: rect.minX + 10.0,
                y: rect.minY + 13.5,
                size: 11.5,
                weight: .bold,
                color: valueColor,
                align: .left,
                monoDigits: true
            )
            canvas.drawText(
                text: metrics.compactOverlayLabel,
                x: rect.maxX - 10.0,
                y: rect.minY + 13.5,
                size: 9.5,
                weight: .semibold,
                color: textMuted,
                align: .right,
                monoDigits: true
            )
        } else {
            canvas.drawText(
                text: "实时功率波形",
                x: rect.minX + 10.0,
                y: rect.minY + 13.5,
                size: 10.5,
                weight: .semibold,
                color: textMuted,
                align: .left,
                monoDigits: false
            )
            canvas.drawText(
                text: valueText,
                x: rect.maxX - 10.0,
                y: rect.minY + 13.5,
                size: 12.5,
                weight: .bold,
                color: valueColor,
                align: .right,
                monoDigits: true
            )
        }

        let plotRect = DashRect(
            x: rect.minX + 10.0,
            y: rect.minY + 26.0,
            width: rect.width - 20.0,
            height: rect.height - 34.0
        )
        let zeroY = plotRect.minY + plotRect.height * 0.72

        // Dashed zero baseline
        let zeroPath = DashPath()
        zeroPath.moveTo(plotRect.minX, zeroY)
        zeroPath.lineTo(plotRect.maxX, zeroY)
        canvas.strokePath(
            path: zeroPath,
            color: zeroLineColor,
            lineWidth: 1.0,
            cap: .butt,
            join: .miter,
            dash: [3.0, 3.0]
        )

        if samples.count >= 2 {
            let strokeColor = isRegen ? accentRegen : (outputFrac > 0.78 ? accentHigh : accentOutput)
            let fillColor = DashColor(
                r: strokeColor.r,
                g: strokeColor.g,
                b: strokeColor.b,
                a: isLightTheme ? 0.14 : 0.18
            )
            let linePath = DashPath()
            let areaPath = DashPath()
            let denom = Double(samples.count - 1)
            for (idx, rawW) in samples.enumerated() {
                let x = plotRect.minX + plotRect.width * Double(idx) / denom
                let y: Double
                if rawW >= 0 {
                    let frac = min(1.0, rawW / maxOutputW)
                    y = zeroY - frac * (zeroY - plotRect.minY)
                } else {
                    let frac = min(1.0, abs(rawW) / maxRegenW)
                    y = zeroY + frac * (plotRect.maxY - zeroY)
                }
                if idx == 0 {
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

            canvas.fillPath(path: areaPath, color: fillColor)
            canvas.strokePath(
                path: linePath,
                color: strokeColor,
                lineWidth: 2.2,
                cap: .round,
                join: .round,
                dash: nil
            )
        } else {
            canvas.drawText(
                text: "等待功率采样...",
                x: plotRect.midX,
                y: plotRect.midY,
                size: 10.5,
                weight: .medium,
                color: textMuted,
                align: .center,
                monoDigits: false
            )
        }
        canvas.restore()
    }
}
