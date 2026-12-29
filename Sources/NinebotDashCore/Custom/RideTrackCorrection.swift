// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Display only. Never feed reconstructed positions to recording, calibration or export.
public enum RideTrackCorrection {
    public static func displayPoints(_ points: [TripTrackPoint], segments: [TripSegmentDescriptor]? = nil) -> [TripTrackPoint] {
        let starts = Set((segments ?? []).dropFirst().map(\.pointStartIndex))
        return corrected(points, breaks: starts, separateRuns: false)
    }

    /// Playback and map polylines split at time and edit boundaries; preserve valid segment-start coordinates.
    static func corrected(_ points: [TripTrackPoint], breaks: Set<Int>, separateRuns: Bool) -> [TripTrackPoint] {
        var output = points
        var lastGood: Int?
        var recoveryStart: Int?
        var runStart = 0
        var freezeOrigin: Int?
        var freezeExpected = 0.0
        let maxGap = RideAnalyticsThresholds.default.maxContinuousGapSec
        for i in points.indices {
            let p = points[i]
            guard p.hasValidCoordinate, p.timestamp.isFinite else {
                lastGood = nil
                recoveryStart = nil
                freezeOrigin = nil
                freezeExpected = 0
                if p.hasValidCoordinate { output[i] = replacingPosition(p) }
                continue
            }
            guard let anchor = lastGood else {
                lastGood = i
                runStart = i
                freezeOrigin = i
                freezeExpected = 0
                continue
            }
            let prev = points[i - 1]
            let dt = p.timestamp - prev.timestamp
            if breaks.contains(i) || dt <= 0 || dt > maxGap {
                recoveryStart = nil
                runStart = i
                lastGood = i
                freezeOrigin = i
                freezeExpected = 0
                continue
            }

            let a = output[anchor]
            if prev.hasValidSpeed && p.hasValidSpeed && max(prev.speedKmh, p.speedKmh) < 1.5 && recoveryStart == nil {
                // A stopped vehicle cannot follow a drifting fix, even if accuracy improves.
                if p.latitude != a.latitude || p.longitude != a.longitude {
                    output[i] = replacingPosition(p, latitude: a.latitude, longitude: a.longitude)
                }
                lastGood = i
                freezeOrigin = i
                freezeExpected = 0
                continue
            }
            if recoveryStart == nil && plausible(a, p) {
                var cumulativeFreeze = false
                if a.hasValidSpeed && p.hasValidSpeed {
                    let originIdx = freezeOrigin ?? anchor
                    let origin = output[originIdx]
                    let stepExpected = travel(a, p)
                    let netDist = distance(origin, p)
                    let nextExpected = freezeExpected + stepExpected
                    if nextExpected > 0 && netDist < max(1.0, nextExpected * 0.18) {
                        freezeExpected = nextExpected
                        let freezeDt = p.timestamp - origin.timestamp
                        let avgSpeedKmh = freezeDt > 0 ? (freezeExpected / freezeDt * 3.6) : max(a.speedKmh, p.speedKmh)
                        let noise = min(15.0, max(6.0, max(origin.horizontalAccuracyMeters ?? 12.0, p.horizontalAccuracyMeters ?? 12.0)))
                        let minExpected = avgSpeedKmh >= 8.0 ? 3.0 : max(8.0, noise)
                        if freezeExpected >= minExpected && netDist < freezeExpected * 0.18 {
                            cumulativeFreeze = true
                        }
                    } else {
                        freezeOrigin = i
                        freezeExpected = 0
                    }
                } else {
                    freezeOrigin = i
                    freezeExpected = 0
                }
                if !cumulativeFreeze {
                    lastGood = i
                    continue
                }
            }

            // Some receivers alternate between a nearly frozen fix and a double step.
            // Validate the pair against integrated travel rather than rejecting every fix.
            if recoveryStart == nil, i + 1 < points.count, !breaks.contains(i + 1),
               a.hasValidSpeed, p.hasValidSpeed, travel(a, p) >= 3,
               distance(a, p) < travel(a, p) * 0.18 {
                let next = points[i + 1]
                if next.hasValidCoordinate, next.timestamp > p.timestamp,
                   bridge(points, from: anchor, to: i + 1, runStart: runStart, output: &output,
                          allowInitialCourse: true) {
                    lastGood = i
                    freezeOrigin = i
                    freezeExpected = 0
                    continue
                }
            }

            // Require two consistent steps before accepting a new cluster. Never draw the
            // jump to its first point, even if that point happens to be a genuine reacquisition.
            output[i] = replacingPosition(p)
            guard let candidate = recoveryStart, plausible(prev, p) else {
                recoveryStart = i
                continue
            }
            guard i - candidate >= 2 else { continue }
            var first = candidate
            // The first suspect sample may itself have been a spike or frozen coordinate.
            if first == anchor + 1 { first += 1 }
            if !bridge(points, from: anchor, to: first, runStart: runStart, output: &output) {
                runStart = first
            }
            for j in first...i { output[j] = points[j] }
            recoveryStart = nil
            lastGood = i
            freezeOrigin = i
            freezeExpected = 0
        }
        return output
    }

    private static func distance(_ a: TripTrackPoint, _ b: TripTrackPoint) -> Double {
        TripGeoMath.haversineMeters(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
    }

    private static func travel(_ a: TripTrackPoint, _ b: TripTrackPoint) -> Double {
        (a.speedKmh + b.speedKmh) * (b.timestamp - a.timestamp) / 7.2
    }

    private static func plausible(_ a: TripTrackPoint, _ b: TripTrackPoint) -> Bool {
        let step = distance(a, b)
        let dt = b.timestamp - a.timestamp
        guard step <= dt * 160 / 3.6 else { return false }
        guard a.hasValidSpeed && b.hasValidSpeed else { return true }
        // Recorded speed is the selected telemetry source, not necessarily wheel speed.
        let expected = travel(a, b)
        let noise = min(15, max(6, max(a.horizontalAccuracyMeters ?? 12, b.horizontalAccuracyMeters ?? 12)))
        if expected >= 3 && step < expected * 0.18 { return false }
        return step <= expected * 1.5 + noise
    }

    /// Short, straight gap only. Use distance travelled along the previous course and
    /// distribute the residual to the confirmed endpoint. A phone in a pocket can rotate freely.
    private static func bridge(_ points: [TripTrackPoint], from start: Int, to end: Int,
                               runStart: Int, output: inout [TripTrackPoint], allowInitialCourse: Bool = false) -> Bool {
        let a = output[start], b = points[end]
        guard b.timestamp - a.timestamp <= 4, abs(b.longitude - a.longitude) < 180 else { return false }
        let displacement = distance(a, b)
        guard displacement >= 4 else { return false }
        if start > runStart {
            let before = output[start - 1]
            let baseline = distance(before, a)
            let span = distance(before, b)
            guard baseline >= 4,
                  span * span >= baseline * baseline + displacement * displacement + 1.8 * baseline * displacement else { return false }
        } else if !allowInitialCourse {
            return false
        }
        var total = 0.0
        for j in (start + 1)...end {
            let prev = points[j - 1], next = points[j]
            guard prev.hasValidSpeed, next.hasValidSpeed,
                  min(prev.speedKmh, next.speedKmh) >= 5, max(prev.speedKmh, next.speedKmh) <= 160 else { return false }
            total += travel(prev, next)
        }
        guard abs(displacement - total) <= max(3, total * 0.25),
              displacement <= (b.timestamp - a.timestamp) * 160 / 3.6 else { return false }
        var travelled = 0.0
        for j in (start + 1)..<end {
            travelled += travel(points[j - 1], points[j])
            let fraction = travelled / total
            output[j] = replacingPosition(points[j], latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                                          longitude: a.longitude + (b.longitude - a.longitude) * fraction)
        }
        return true
    }

    private static func replacingPosition(_ p: TripTrackPoint, latitude: Double = 0, longitude: Double = 0) -> TripTrackPoint {
        TripTrackPoint(timestamp: p.timestamp, latitude: latitude, longitude: longitude,
                       altitudeMeters: p.altitudeMeters, speedKmh: p.speedKmh, powerWatts: p.powerWatts,
                       cellDeltaMv: p.cellDeltaMv, cellDeltaSampleTimestamp: p.cellDeltaSampleTimestamp,
                       voltageV: p.voltageV, currentA: p.currentA, socPercent: p.socPercent, gearRaw: p.gearRaw)
    }
}
