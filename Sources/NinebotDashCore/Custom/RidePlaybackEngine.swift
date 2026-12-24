// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Phase 6: Offline Ride Playback Engine (Strictly Read-Only, Zero BLE / Control / Write)

public struct RidePlaybackFrame: Sendable, Equatable {
    public let elapsedSec: TimeInterval
    public let totalDurationSec: TimeInterval
    /// Playback timeline timestamp (`startTimestamp + elapsedSec`), strictly separated from sample timestamp.
    public let timestamp: TimeInterval
    /// Underlying real sample timestamp when matched/interpolated (`nil` inside telemetry gaps).
    public let sampleTimestamp: TimeInterval?
    public let distanceKm: Double
    public let latitude: Double
    public let longitude: Double
    public let hasValidCoordinate: Bool
    public let lastKnownLatitude: Double?
    public let lastKnownLongitude: Double?
    public let isTelemetryGap: Bool
    public let gapDurationSec: TimeInterval?
    public let speedKmh: Double
    public let powerWatts: Double?
    public let voltageV: Double?
    public let currentA: Double?
    public let socPercent: Int?
    public let cellDeltaMv: Int?
    public let altitudeMeters: Double
    public let gearRaw: Int?
    public let nearestTrackIndex: Int
}

public final class RidePlaybackEngine: Sendable {
    public let trip: RecordedTrip
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval
    public let totalDurationSec: TimeInterval
    public let cumulativeDistancesKm: [Double]
    /// Continuous GPS polyline segments split at telemetry gaps (> 5s) or invalid coordinates (V3-05 Rev 2).
    public let routeCoordinateSegments: [[(latitude: Double, longitude: Double)]]

    private let sortedPoints: [TripTrackPoint]
    private let lastValidCoordAtOrBefore: [(Double, Double)?]

    public init(trip: RecordedTrip) {
        self.trip = trip
        var valid: [TripTrackPoint] = []
        valid.reserveCapacity(trip.trackPoints.count)
        var lastTs: TimeInterval?
        for p in trip.trackPoints where p.timestamp.isFinite {
            if let prev = lastTs, p.timestamp <= prev { continue }
            lastTs = p.timestamp
            valid.append(p)
        }
        self.sortedPoints = valid

        let summaryStart = trip.summary.startedAt.isFinite ? trip.summary.startedAt : nil
        let summaryDur = (trip.summary.durationSec.isFinite && trip.summary.durationSec > 0) ? trip.summary.durationSec : 0.0
        let summaryEnd = trip.summary.endedAt.isFinite ? trip.summary.endedAt : nil

        let firstPointTs = valid.first?.timestamp
        let lastPointTs = valid.last?.timestamp

        let resolvedStart: TimeInterval
        if let s = summaryStart, let f = firstPointTs {
            resolvedStart = min(s, f)
        } else {
            resolvedStart = summaryStart ?? firstPointTs ?? 0.0
        }

        let candidateEnds: [TimeInterval] = [
            resolvedStart + summaryDur,
            summaryEnd ?? resolvedStart,
            lastPointTs ?? resolvedStart
        ]
        let resolvedEnd = max(resolvedStart, candidateEnds.max() ?? resolvedStart)

        self.startTimestamp = resolvedStart
        self.endTimestamp = resolvedEnd
        self.totalDurationSec = max(0.0, resolvedEnd - resolvedStart)

        let maxGap = RideAnalyticsThresholds.default.maxContinuousGapSec
        var dists: [Double] = []
        dists.reserveCapacity(valid.count)
        var lastCoords: [(Double, Double)?] = []
        lastCoords.reserveCapacity(valid.count)
        var segments: [[(latitude: Double, longitude: Double)]] = []
        var currentSeg: [(latitude: Double, longitude: Double)] = []

        var acc = 0.0
        var latestValidCoord: (Double, Double)? = nil

        for i in 0..<valid.count {
            let p = valid[i]
            let coordValid = TripGeoMath.isValidCoordinate(latitude: p.latitude, longitude: p.longitude)
            if i > 0 {
                let prev = valid[i - 1]
                let dt = p.timestamp - prev.timestamp
                if dt > 0 && dt <= maxGap {
                    if prev.hasValidSpeed && p.hasValidSpeed {
                        acc += max(0.0, 0.5 * (prev.speedKmh + p.speedKmh) / 3600.0 * dt)
                    } else if prev.hasValidCoordinate && p.hasValidCoordinate {
                        let stepM = TripGeoMath.haversineMeters(lat1: prev.latitude, lon1: prev.longitude, lat2: p.latitude, lon2: p.longitude)
                        if stepM.isFinite && (stepM / dt) * 3.6 <= 160.0 {
                            acc += stepM / 1000.0
                        }
                    }
                } else {
                    if currentSeg.count >= 2 { segments.append(currentSeg) }
                    currentSeg.removeAll(keepingCapacity: true)
                }
            }
            if coordValid {
                let c = (p.latitude, p.longitude)
                latestValidCoord = c
                currentSeg.append(c)
            } else {
                if currentSeg.count >= 2 { segments.append(currentSeg) }
                currentSeg.removeAll(keepingCapacity: true)
            }
            dists.append(acc)
            lastCoords.append(latestValidCoord)
        }
        if currentSeg.count >= 2 { segments.append(currentSeg) }

        self.cumulativeDistancesKm = dists
        self.lastValidCoordAtOrBefore = lastCoords
        self.routeCoordinateSegments = segments
    }

    public var isPlayable: Bool { sortedPoints.count >= 1 && totalDurationSec > 0 }

    public func frame(atElapsed elapsedSec: TimeInterval) -> RidePlaybackFrame {
        let clampedElapsed = min(totalDurationSec, max(0.0, elapsedSec.isFinite ? elapsedSec : 0.0))
        let targetTs = startTimestamp + clampedElapsed
        let maxGap = RideAnalyticsThresholds.default.maxContinuousGapSec
        let hitEps: TimeInterval = 1e-6

        guard !sortedPoints.isEmpty else {
            return makeGapFrame(
                elapsedSec: clampedElapsed, targetTs: targetTs, distanceKm: 0,
                gapDurationSec: totalDurationSec > 0 ? totalDurationSec : nil,
                lastKnown: nil, altitudeMeters: 0, nearestTrackIndex: 0
            )
        }

        let first = sortedPoints[0]
        let lastIndex = sortedPoints.count - 1
        let last = sortedPoints[lastIndex]

        // 1. Exact hit on first or last sample point always wins.
        if abs(targetTs - first.timestamp) <= hitEps {
            return makeExactFrame(index: 0, elapsedSec: clampedElapsed, playbackTs: targetTs)
        }
        if abs(targetTs - last.timestamp) <= hitEps {
            return makeExactFrame(index: lastIndex, elapsedSec: clampedElapsed, playbackTs: targetTs)
        }

        // 2. Leading missing region (summary start -> first sample point).
        if targetTs < first.timestamp - hitEps {
            let leadingSpan = max(first.timestamp - startTimestamp, first.timestamp - targetTs)
            return makeGapFrame(
                elapsedSec: clampedElapsed, targetTs: targetTs, distanceKm: 0,
                gapDurationSec: leadingSpan, lastKnown: nil, altitudeMeters: 0, nearestTrackIndex: 0
            )
        }

        // 3. Trailing missing region (last sample point -> summary end).
        if targetTs > last.timestamp + hitEps {
            let trailingSpan = max(endTimestamp - last.timestamp, targetTs - last.timestamp)
            return makeGapFrame(
                elapsedSec: clampedElapsed, targetTs: targetTs,
                distanceKm: cumulativeDistancesKm[lastIndex],
                gapDurationSec: trailingSpan,
                lastKnown: lastValidCoordAtOrBefore[lastIndex],
                altitudeMeters: last.altitudeMeters,
                nearestTrackIndex: lastIndex
            )
        }

        // 4. Binary search for interior segment [lo, hi] where sortedPoints[lo].timestamp <= targetTs <= sortedPoints[hi].timestamp
        var lo = 0, hi = lastIndex
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if sortedPoints[mid].timestamp <= targetTs { lo = mid } else { hi = mid }
        }
        let a = sortedPoints[lo], b = sortedPoints[hi]

        // Exact hit on either endpoint of a segment ALWAYS returns the real sample frame (never misclassified as gap).
        if abs(targetTs - a.timestamp) <= hitEps {
            return makeExactFrame(index: lo, elapsedSec: clampedElapsed, playbackTs: targetTs)
        }
        if abs(targetTs - b.timestamp) <= hitEps {
            return makeExactFrame(index: hi, elapsedSec: clampedElapsed, playbackTs: targetTs)
        }

        // Strictly inside open interval (a.timestamp, b.timestamp)
        let dt = b.timestamp - a.timestamp
        if dt > maxGap {
            return makeGapFrame(
                elapsedSec: clampedElapsed, targetTs: targetTs,
                distanceKm: cumulativeDistancesKm[lo],
                gapDurationSec: dt,
                lastKnown: lastValidCoordAtOrBefore[lo],
                altitudeMeters: a.altitudeMeters,
                nearestTrackIndex: lo
            )
        }

        let frac = dt > 0 ? min(1.0, max(0.0, (targetTs - a.timestamp) / dt)) : 0.0
        func lerp(_ x: Double, _ y: Double) -> Double { x + (y - x) * frac }
        func lerpOpt(_ x: Double?, _ y: Double?) -> Double? {
            if let x, let y { return lerp(x, y) }
            return frac < 0.5 ? x : y
        }

        let validCoord = TripGeoMath.isValidCoordinate(latitude: a.latitude, longitude: a.longitude)
            && TripGeoMath.isValidCoordinate(latitude: b.latitude, longitude: b.longitude)
        let lat = validCoord ? lerp(a.latitude, b.latitude) : 0.0
        let lon = validCoord ? lerp(a.longitude, b.longitude) : 0.0
        let lastKnown = validCoord ? (lat, lon) : lastValidCoordAtOrBefore[lo]
        let dist = lerp(cumulativeDistancesKm[lo], cumulativeDistancesKm[hi])
        let nearestIdx = frac < 0.5 ? lo : hi

        let interpSpeedKmh: Double = {
            if a.hasValidSpeed && b.hasValidSpeed { return max(0.0, lerp(a.speedKmh, b.speedKmh)) }
            if a.hasValidSpeed { return a.speedKmh }
            if b.hasValidSpeed { return b.speedKmh }
            return 0.0
        }()

        return RidePlaybackFrame(
            elapsedSec: clampedElapsed, totalDurationSec: totalDurationSec,
            timestamp: targetTs, sampleTimestamp: targetTs,
            distanceKm: dist, latitude: lat, longitude: lon, hasValidCoordinate: validCoord,
            lastKnownLatitude: lastKnown?.0,
            lastKnownLongitude: lastKnown?.1,
            isTelemetryGap: false,
            gapDurationSec: nil,
            speedKmh: interpSpeedKmh,
            powerWatts: lerpOpt(a.powerWatts, b.powerWatts),
            voltageV: lerpOpt(a.voltageV, b.voltageV),
            currentA: lerpOpt(a.currentA, b.currentA),
            socPercent: frac < 0.5 ? a.socPercent : (b.socPercent ?? a.socPercent),
            cellDeltaMv: frac < 0.5 ? a.cellDeltaMv : (b.cellDeltaMv ?? a.cellDeltaMv),
            altitudeMeters: (a.hasValidAltitude && b.hasValidAltitude) ? lerp(a.altitudeMeters, b.altitudeMeters) : (a.hasValidAltitude ? a.altitudeMeters : (b.hasValidAltitude ? b.altitudeMeters : 0.0)),
            gearRaw: frac < 0.5 ? a.gearRaw : (b.gearRaw ?? a.gearRaw),
            nearestTrackIndex: nearestIdx
        )
    }

    /// Builds a read-only `TelemetrySnapshot` for in-app dashboard theme preview during offline playback.
    /// Explicitly sets `isSimulated = true`, `bleConnected = false`, `dashboardConnected = false`.
    /// During a telemetry gap, clears live speed/power/battery/GPS so stale values are never fabricated.
    public func makeTelemetrySnapshot(for frame: RidePlaybackFrame) -> TelemetrySnapshot {
        let gear: VehicleGearReading = (!frame.isTelemetryGap ? frame.gearRaw : nil)
            .map { VehicleGearReading.fromNinebotRaw($0) } ?? VehicleGearReading()
        let avgSpd = frame.elapsedSec > 1.0 ? (frame.distanceKm / (frame.elapsedSec / 3600.0)) : frame.speedKmh
        return TelemetrySnapshot(
            speedKmh: frame.isTelemetryGap ? 0.0 : frame.speedKmh,
            maxSpeedKmh: max(frame.speedKmh, trip.summary.maxSpeedKmh),
            avgSpeedKmh: avgSpd,
            tripDistanceKm: frame.distanceKm,
            tripDurationSec: frame.elapsedSec,
            altitudeMeters: frame.altitudeMeters,
            hasGPSFix: !frame.isTelemetryGap && frame.hasValidCoordinate,
            telemetrySource: .demo,
            vehiclePowerWatts: frame.isTelemetryGap ? nil : frame.powerWatts,
            peakPowerWatts: trip.summary.peakPowerWatts,
            peakRegenWatts: trip.summary.peakRegenWatts,
            vehicleBatteryPercent: frame.isTelemetryGap ? nil : frame.socPercent,
            vehicleBatteryVoltage: frame.isTelemetryGap ? nil : frame.voltageV,
            batterySourceKind: (!frame.isTelemetryGap && frame.socPercent != nil) ? .vehicleBLE : .none,
            bleConnected: false,
            timestamp: Date(timeIntervalSince1970: frame.timestamp),
            isSimulated: true,
            dashboardConnected: false,
            maxScaleKmh: max(60.0, min(160.0, ceil(max(60.0, trip.summary.maxSpeedKmh) / 20.0) * 20.0)),
            vehicleGear: gear
        )
    }

    private func makeExactFrame(index: Int, elapsedSec: TimeInterval, playbackTs: TimeInterval) -> RidePlaybackFrame {
        let p = sortedPoints[index]
        let validCoord = TripGeoMath.isValidCoordinate(latitude: p.latitude, longitude: p.longitude)
        let lastKnown = validCoord ? (p.latitude, p.longitude) : lastValidCoordAtOrBefore[index]
        return RidePlaybackFrame(
            elapsedSec: elapsedSec, totalDurationSec: totalDurationSec,
            timestamp: playbackTs, sampleTimestamp: p.timestamp,
            distanceKm: cumulativeDistancesKm[index],
            latitude: validCoord ? p.latitude : 0.0,
            longitude: validCoord ? p.longitude : 0.0,
            hasValidCoordinate: validCoord,
            lastKnownLatitude: lastKnown?.0,
            lastKnownLongitude: lastKnown?.1,
            isTelemetryGap: false,
            gapDurationSec: nil,
            speedKmh: max(0.0, p.speedKmh), powerWatts: p.powerWatts, voltageV: p.voltageV,
            currentA: p.currentA, socPercent: p.socPercent, cellDeltaMv: p.cellDeltaMv,
            altitudeMeters: p.altitudeMeters, gearRaw: p.gearRaw, nearestTrackIndex: index
        )
    }

    private func makeGapFrame(
        elapsedSec: TimeInterval,
        targetTs: TimeInterval,
        distanceKm: Double,
        gapDurationSec: TimeInterval?,
        lastKnown: (Double, Double)?,
        altitudeMeters: Double,
        nearestTrackIndex: Int
    ) -> RidePlaybackFrame {
        RidePlaybackFrame(
            elapsedSec: elapsedSec, totalDurationSec: totalDurationSec,
            timestamp: targetTs, sampleTimestamp: nil,
            distanceKm: distanceKm,
            latitude: lastKnown?.0 ?? 0.0,
            longitude: lastKnown?.1 ?? 0.0,
            hasValidCoordinate: false,
            lastKnownLatitude: lastKnown?.0,
            lastKnownLongitude: lastKnown?.1,
            isTelemetryGap: true,
            gapDurationSec: gapDurationSec,
            speedKmh: 0.0,
            powerWatts: nil,
            voltageV: nil,
            currentA: nil,
            socPercent: nil,
            cellDeltaMv: nil,
            altitudeMeters: altitudeMeters,
            gearRaw: nil,
            nearestTrackIndex: nearestTrackIndex
        )
    }
}
