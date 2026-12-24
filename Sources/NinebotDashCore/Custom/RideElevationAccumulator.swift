// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Active altitude measurement source used for elevation denoising and hysteresis selection.
public enum RideAltitudeSource: String, Codable, Equatable, Sendable {
    case unknown
    case gps
    case barometric
}

/// Output snapshot produced by `AltitudeFusionFilter`.
public struct AltitudeFilterOutput: Equatable, Sendable {
    public let altitudeMeters: Double
    public let isValid: Bool
    public let source: RideAltitudeSource

    public init(altitudeMeters: Double, isValid: Bool, source: RideAltitudeSource) {
        self.altitudeMeters = altitudeMeters
        self.isValid = isValid
        self.source = source
    }

    public static let invalid = AltitudeFilterOutput(altitudeMeters: 0.0, isValid: false, source: .unknown)
}

/// Pure, deterministic barometric + GPS altitude denoiser shared between `LocationMotionProvider`
/// and unit tests in `NinebotDashCoreTests`.
///
/// - Filters out invalid or noisy GPS altitude (`verticalAccuracy < 0 || verticalAccuracy > 20.0`).
/// - Applies a 5-point sliding median + exponential low-pass filter on valid GPS altitude samples.
/// - When `CMAltimeter` relative barometric altitude is available, anchors to the first valid GPS
///   altitude and adds smoothed relative barometric delta.
/// - Rebuilds filter state cleanly across GPS dropout / fix recovery and source switches.
public struct AltitudeFusionFilter: Equatable, Sendable {
    public static let defaultMaxVerticalAccuracyMeters: Double = 20.0
    public static let defaultMedianWindowSize: Int = 5
    public static let defaultGPSLowPassAlpha: Double = 0.25
    public static let defaultBaroLowPassAlpha: Double = 0.35
    public static let defaultBaroStaleTimeoutSec: TimeInterval = 5.0
    public static let defaultFixGapResetSec: TimeInterval = 5.0

    public let maxVerticalAccuracyMeters: Double
    public let medianWindowSize: Int
    public let gpsLowPassAlpha: Double
    public let baroLowPassAlpha: Double
    public let baroStaleTimeoutSec: TimeInterval
    public let fixGapResetSec: TimeInterval

    private var gpsMedianWindow: [Double] = []
    private var smoothedGPSAltitude: Double? = nil
    private var lastValidGPSTimestamp: TimeInterval? = nil

    private var baroEnabled: Bool = false
    private var smoothedBaroRelative: Double? = nil
    private var lastBaroTimestamp: TimeInterval? = nil
    private var baroBaseGPSAltitude: Double? = nil
    private var baroBaseRelativeAltitude: Double? = nil

    public private(set) var currentOutput: AltitudeFilterOutput = .invalid

    public init(
        maxVerticalAccuracyMeters: Double = AltitudeFusionFilter.defaultMaxVerticalAccuracyMeters,
        medianWindowSize: Int = AltitudeFusionFilter.defaultMedianWindowSize,
        gpsLowPassAlpha: Double = AltitudeFusionFilter.defaultGPSLowPassAlpha,
        baroLowPassAlpha: Double = AltitudeFusionFilter.defaultBaroLowPassAlpha,
        baroStaleTimeoutSec: TimeInterval = AltitudeFusionFilter.defaultBaroStaleTimeoutSec,
        fixGapResetSec: TimeInterval = AltitudeFusionFilter.defaultFixGapResetSec
    ) {
        self.maxVerticalAccuracyMeters = max(1.0, maxVerticalAccuracyMeters)
        self.medianWindowSize = max(1, medianWindowSize)
        self.gpsLowPassAlpha = min(1.0, max(0.05, gpsLowPassAlpha))
        self.baroLowPassAlpha = min(1.0, max(0.05, baroLowPassAlpha))
        self.baroStaleTimeoutSec = max(1.0, baroStaleTimeoutSec)
        self.fixGapResetSec = max(1.0, fixGapResetSec)
    }

    public mutating func reset() {
        gpsMedianWindow.removeAll(keepingCapacity: true)
        smoothedGPSAltitude = nil
        lastValidGPSTimestamp = nil
        baroEnabled = false
        smoothedBaroRelative = nil
        lastBaroTimestamp = nil
        baroBaseGPSAltitude = nil
        baroBaseRelativeAltitude = nil
        currentOutput = .invalid
    }

    /// Marks the GPS fix as lost/invalid. If barometric altimeter is anchored and fresh, keeps baro active;
    /// otherwise marks altitude invalid so downstream accumulators break and rebuild anchor on recovery.
    public mutating func markGPSInvalid(at timestamp: TimeInterval) -> AltitudeFilterOutput {
        gpsMedianWindow.removeAll(keepingCapacity: true)
        smoothedGPSAltitude = nil
        lastValidGPSTimestamp = nil

        if isBaroFresh(at: timestamp),
           let baseGPS = baroBaseGPSAltitude,
           let baseRel = baroBaseRelativeAltitude,
           let curRel = smoothedBaroRelative {
            currentOutput = AltitudeFilterOutput(
                altitudeMeters: baseGPS + (curRel - baseRel),
                isValid: true,
                source: .barometric
            )
            return currentOutput
        }

        currentOutput = .invalid
        return currentOutput
    }

    /// Marks barometric altimeter as stopped/unavailable (e.g., error or stop).
    /// Transitions cleanly back to GPS if a recent smoothed GPS altitude is available.
    public mutating func markBarometerUnavailable(at timestamp: TimeInterval) -> AltitudeFilterOutput {
        baroEnabled = false
        smoothedBaroRelative = nil
        lastBaroTimestamp = nil
        baroBaseGPSAltitude = nil
        baroBaseRelativeAltitude = nil

        if let gpsAlt = smoothedGPSAltitude,
           let gpsTs = lastValidGPSTimestamp,
           (timestamp - gpsTs) <= fixGapResetSec {
            currentOutput = AltitudeFilterOutput(altitudeMeters: gpsAlt, isValid: true, source: .gps)
        } else {
            currentOutput = .invalid
        }
        return currentOutput
    }

    /// Ingests a relative barometric altitude sample from `CMAltimeter`.
    @discardableResult
    public mutating func ingestBarometer(
        relativeAltitudeMeters: Double,
        timestamp: TimeInterval
    ) -> AltitudeFilterOutput {
        guard relativeAltitudeMeters.isFinite, timestamp.isFinite else {
            return currentOutput
        }
        baroEnabled = true
        lastBaroTimestamp = timestamp

        let smoothed: Double
        if let prev = smoothedBaroRelative {
            smoothed = prev + baroLowPassAlpha * (relativeAltitudeMeters - prev)
        } else {
            smoothed = relativeAltitudeMeters
        }
        smoothedBaroRelative = smoothed

        // Anchor to first valid GPS altitude if available and not yet anchored.
        if baroBaseGPSAltitude == nil, let gpsAlt = smoothedGPSAltitude {
            baroBaseGPSAltitude = gpsAlt
            baroBaseRelativeAltitude = smoothed
        }

        if let baseGPS = baroBaseGPSAltitude, let baseRel = baroBaseRelativeAltitude {
            currentOutput = AltitudeFilterOutput(
                altitudeMeters: baseGPS + (smoothed - baseRel),
                isValid: true,
                source: .barometric
            )
        }
        return currentOutput
    }

    /// Ingests a raw GPS altitude reading with its `verticalAccuracy`.
    @discardableResult
    public mutating func ingestGPS(
        altitudeMeters: Double,
        verticalAccuracyMeters: Double,
        timestamp: TimeInterval
    ) -> AltitudeFilterOutput {
        guard timestamp.isFinite else { return currentOutput }

        let gpsValid = altitudeMeters.isFinite
            && altitudeMeters > -500.0
            && altitudeMeters < 9000.0
            && verticalAccuracyMeters.isFinite
            && verticalAccuracyMeters >= 0.0
            && verticalAccuracyMeters <= maxVerticalAccuracyMeters

        guard gpsValid else {
            // Do not pollute GPS median window with bad verticalAccuracy samples.
            if isBaroFresh(at: timestamp),
               let baseGPS = baroBaseGPSAltitude,
               let baseRel = baroBaseRelativeAltitude,
               let curRel = smoothedBaroRelative {
                currentOutput = AltitudeFilterOutput(
                    altitudeMeters: baseGPS + (curRel - baseRel),
                    isValid: true,
                    source: .barometric
                )
            } else {
                // If GPS altitude has been invalid past the gap window (or never valid), mark invalid.
                if let lastTs = lastValidGPSTimestamp, (timestamp - lastTs) <= fixGapResetSec,
                   let prevGPS = smoothedGPSAltitude {
                    currentOutput = AltitudeFilterOutput(altitudeMeters: prevGPS, isValid: true, source: .gps)
                } else {
                    gpsMedianWindow.removeAll(keepingCapacity: true)
                    smoothedGPSAltitude = nil
                    currentOutput = .invalid
                }
            }
            return currentOutput
        }

        // Rebuild GPS smoothing window after a fix gap / dropout recovery.
        if let lastTs = lastValidGPSTimestamp, (timestamp - lastTs) > fixGapResetSec {
            gpsMedianWindow.removeAll(keepingCapacity: true)
            smoothedGPSAltitude = nil
        }
        lastValidGPSTimestamp = timestamp

        gpsMedianWindow.append(altitudeMeters)
        if gpsMedianWindow.count > medianWindowSize {
            gpsMedianWindow.removeFirst(gpsMedianWindow.count - medianWindowSize)
        }
        let median = computeMedian(gpsMedianWindow)
        let smoothed: Double
        if let prev = smoothedGPSAltitude {
            smoothed = prev + gpsLowPassAlpha * (median - prev)
        } else {
            smoothed = median
        }
        smoothedGPSAltitude = smoothed

        // If barometric altimeter is active & fresh, prefer baro anchored to first valid GPS altitude.
        if isBaroFresh(at: timestamp), let curRel = smoothedBaroRelative {
            if baroBaseGPSAltitude == nil {
                baroBaseGPSAltitude = smoothed
                baroBaseRelativeAltitude = curRel
            }
            if let baseGPS = baroBaseGPSAltitude, let baseRel = baroBaseRelativeAltitude {
                currentOutput = AltitudeFilterOutput(
                    altitudeMeters: baseGPS + (curRel - baseRel),
                    isValid: true,
                    source: .barometric
                )
                return currentOutput
            }
        }

        // Pure GPS fallback.
        currentOutput = AltitudeFilterOutput(altitudeMeters: smoothed, isValid: true, source: .gps)
        return currentOutput
    }

    private func isBaroFresh(at timestamp: TimeInterval) -> Bool {
        guard baroEnabled, let lastBaro = lastBaroTimestamp else { return false }
        let age = timestamp - lastBaro
        return age >= -1.0 && age <= baroStaleTimeoutSec
    }

    private func computeMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let count = sorted.count
        guard count > 0 else { return 0.0 }
        if count % 2 == 1 {
            return sorted[count / 2]
        }
        return 0.5 * (sorted[count / 2 - 1] + sorted[count / 2])
    }
}

/// Unified elevation gain/loss accumulator shared by BOTH live recording (`CustomRideSessionHub`)
/// and historical split analytics (`RideSplitAnalyzer`).
///
/// Guarantees:
/// - Unified single global hysteresis deadband: `3.0m` (`defaultElevationHysteresisMeters`) shared by both
///   barometric and GPS sources so live summary climb/descent and historical split analytics strictly agree.
/// - Low-speed freeze (`< 2.0 km/h`) and stop-recovery anchor rebuild so stationary pressure/GPS drift
///   never inflates climb/descent when riding resumes.
/// - Source-switch (`barometric <-> gps`) and fix-recovery (invalid altitude / time gap) anchor rebuild
///   so step offsets never register as fake climb/descent.
/// - Invalid altitude (`nil`, non-finite, or `0.0` Schema v2 sentinel when `treatZeroAsInvalid == true`)
///   never contributes and breaks the active anchor.
public struct RideElevationAccumulator: Equatable, Sendable {
    public static let defaultElevationHysteresisMeters: Double = 3.0
    public static let defaultBarometricHysteresisMeters: Double = defaultElevationHysteresisMeters
    public static let defaultGPSHysteresisMeters: Double = defaultElevationHysteresisMeters
    public static let defaultMinMovingSpeedKmh: Double = 2.0
    public static let defaultMaxContinuousGapSec: TimeInterval = 5.0

    public let barometricHysteresisMeters: Double
    public let gpsHysteresisMeters: Double
    public let hysteresisOverrideMeters: Double?
    public let minMovingSpeedKmh: Double
    public let maxContinuousGapSec: TimeInterval

    public private(set) var gainMeters: Double = 0.0
    public private(set) var lossMeters: Double = 0.0
    public private(set) var validSampleCount: Int = 0
    public private(set) var anchorAltitudeMeters: Double? = nil

    private var lastSource: RideAltitudeSource? = nil
    private var wasStationary: Bool = false
    private var lastValidTimestamp: TimeInterval? = nil

    public init(
        barometricHysteresisMeters: Double = RideElevationAccumulator.defaultBarometricHysteresisMeters,
        gpsHysteresisMeters: Double = RideElevationAccumulator.defaultGPSHysteresisMeters,
        hysteresisOverrideMeters: Double? = nil,
        minMovingSpeedKmh: Double = RideElevationAccumulator.defaultMinMovingSpeedKmh,
        maxContinuousGapSec: TimeInterval = RideElevationAccumulator.defaultMaxContinuousGapSec
    ) {
        self.barometricHysteresisMeters = max(0.0, barometricHysteresisMeters.isFinite ? barometricHysteresisMeters : Self.defaultBarometricHysteresisMeters)
        self.gpsHysteresisMeters = max(0.0, gpsHysteresisMeters.isFinite ? gpsHysteresisMeters : Self.defaultGPSHysteresisMeters)
        if let ov = hysteresisOverrideMeters, ov.isFinite {
            self.hysteresisOverrideMeters = max(0.0, ov)
        } else {
            self.hysteresisOverrideMeters = nil
        }
        self.minMovingSpeedKmh = max(0.0, minMovingSpeedKmh.isFinite ? minMovingSpeedKmh : Self.defaultMinMovingSpeedKmh)
        self.maxContinuousGapSec = max(0.5, maxContinuousGapSec.isFinite ? maxContinuousGapSec : Self.defaultMaxContinuousGapSec)
    }

    public mutating func reset() {
        gainMeters = 0.0
        lossMeters = 0.0
        validSampleCount = 0
        anchorAltitudeMeters = nil
        lastSource = nil
        wasStationary = false
        lastValidTimestamp = nil
    }

    /// Explicitly breaks continuity (e.g., non-adjacent track interval or GPS dropout boundary).
    public mutating func breakContinuity() {
        anchorAltitudeMeters = nil
        lastValidTimestamp = nil
    }

    public static func isValidAltitude(_ altitudeMeters: Double, treatZeroAsInvalid: Bool = true) -> Bool {
        guard altitudeMeters.isFinite, altitudeMeters > -500.0, altitudeMeters < 9000.0 else {
            return false
        }
        if treatZeroAsInvalid && abs(altitudeMeters) <= 0.01 {
            return false
        }
        return true
    }

    /// Ingests one altitude observation and returns any newly committed `(gainDelta, lossDelta)` in meters.
    @discardableResult
    public mutating func ingest(
        altitudeMeters: Double?,
        source: RideAltitudeSource = .gps,
        speedKmh: Double?,
        timestamp: TimeInterval? = nil,
        treatZeroAsInvalid: Bool = true
    ) -> (gainDelta: Double, lossDelta: Double) {
        guard let alt = altitudeMeters,
              Self.isValidAltitude(alt, treatZeroAsInvalid: treatZeroAsInvalid) else {
            // Invalid altitude breaks continuity so subsequent fix recovery rebuilds anchor cleanly.
            anchorAltitudeMeters = nil
            lastValidTimestamp = nil
            return (0.0, 0.0)
        }

        let hasValidSpeed = (speedKmh?.isFinite == true) && ((speedKmh ?? -1.0) >= 0.0)
        let isStationary = hasValidSpeed && (speedKmh! < minMovingSpeedKmh)

        // Check time gap break before touching anchor.
        if let ts = timestamp, ts.isFinite, let prevTs = lastValidTimestamp {
            let dt = ts - prevTs
            if dt > maxContinuousGapSec || dt < 0.0 {
                anchorAltitudeMeters = alt
                lastSource = source
                lastValidTimestamp = ts
                wasStationary = isStationary
                validSampleCount += 1
                return (0.0, 0.0)
            }
        }

        // Source switch (barometric <-> gps) rebuilds anchor so inter-sensor offset never registers as climb/descent.
        if let prevSource = lastSource, prevSource != source {
            anchorAltitudeMeters = alt
            lastSource = source
            if let ts = timestamp, ts.isFinite { lastValidTimestamp = ts }
            wasStationary = isStationary
            validSampleCount += 1
            return (0.0, 0.0)
        }

        // Low-speed stationary freeze (< 2.0 km/h): never accumulate climb/descent while stopped.
        if isStationary {
            wasStationary = true
            if anchorAltitudeMeters == nil {
                anchorAltitudeMeters = alt
            }
            lastSource = source
            if let ts = timestamp, ts.isFinite { lastValidTimestamp = ts }
            validSampleCount += 1
            return (0.0, 0.0)
        }

        // Stop recovery: rebuild anchor when resuming movement from stationary state so stationary drift is discarded.
        if wasStationary {
            wasStationary = false
            anchorAltitudeMeters = alt
            lastSource = source
            if let ts = timestamp, ts.isFinite { lastValidTimestamp = ts }
            validSampleCount += 1
            return (0.0, 0.0)
        }

        lastSource = source
        if let ts = timestamp, ts.isFinite { lastValidTimestamp = ts }
        validSampleCount += 1

        guard let anchor = anchorAltitudeMeters else {
            anchorAltitudeMeters = alt
            return (0.0, 0.0)
        }

        let threshold: Double
        if let ov = hysteresisOverrideMeters {
            threshold = ov
        } else if source == .barometric {
            threshold = barometricHysteresisMeters
        } else {
            threshold = gpsHysteresisMeters
        }

        let delta = alt - anchor
        if delta >= threshold {
            gainMeters += delta
            anchorAltitudeMeters = alt
            return (delta, 0.0)
        } else if delta <= -threshold {
            let loss = abs(delta)
            lossMeters += loss
            anchorAltitudeMeters = alt
            return (0.0, loss)
        }
        return (0.0, 0.0)
    }
}
