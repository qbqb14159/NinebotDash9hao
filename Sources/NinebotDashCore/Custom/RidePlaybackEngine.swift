// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Phase 6+: Offline Ride Playback Engine (Strictly Read-Only, Zero BLE / Control / Write)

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
    public let isSegmentBreak: Bool
    public let speedKmh: Double
    public let powerWatts: Double?
    public let voltageV: Double?
    public let currentA: Double?
    public let socPercent: Int?
    public let cellDeltaMv: Int?
    public let altitudeMeters: Double
    public let hasValidAltitude: Bool
    public let gearRaw: Int?
    public let headingDegrees: Double
    public let longitudinalG: Double
    public let nearestTrackIndex: Int

    public init(
        elapsedSec: TimeInterval,
        totalDurationSec: TimeInterval,
        timestamp: TimeInterval,
        sampleTimestamp: TimeInterval?,
        distanceKm: Double,
        latitude: Double,
        longitude: Double,
        hasValidCoordinate: Bool,
        lastKnownLatitude: Double?,
        lastKnownLongitude: Double?,
        isTelemetryGap: Bool,
        gapDurationSec: TimeInterval?,
        isSegmentBreak: Bool = false,
        speedKmh: Double,
        powerWatts: Double?,
        voltageV: Double?,
        currentA: Double?,
        socPercent: Int?,
        cellDeltaMv: Int?,
        altitudeMeters: Double,
        hasValidAltitude: Bool = false,
        gearRaw: Int?,
        headingDegrees: Double = 0,
        longitudinalG: Double = 0,
        nearestTrackIndex: Int
    ) {
        self.elapsedSec = elapsedSec
        self.totalDurationSec = totalDurationSec
        self.timestamp = timestamp
        self.sampleTimestamp = sampleTimestamp
        self.distanceKm = distanceKm
        self.latitude = latitude
        self.longitude = longitude
        self.hasValidCoordinate = hasValidCoordinate
        self.lastKnownLatitude = lastKnownLatitude
        self.lastKnownLongitude = lastKnownLongitude
        self.isTelemetryGap = isTelemetryGap
        self.gapDurationSec = gapDurationSec
        self.isSegmentBreak = isSegmentBreak
        self.speedKmh = speedKmh
        self.powerWatts = powerWatts
        self.voltageV = voltageV
        self.currentA = currentA
        self.socPercent = socPercent
        self.cellDeltaMv = cellDeltaMv
        self.altitudeMeters = altitudeMeters
        self.hasValidAltitude = hasValidAltitude
        self.gearRaw = gearRaw
        self.headingDegrees = headingDegrees
        self.longitudinalG = longitudinalG
        self.nearestTrackIndex = nearestTrackIndex
    }
}

public final class RidePlaybackEngine: Sendable {
    public static let maxSingleFieldCarryGapSec: TimeInterval = 2.5

    public let trip: RecordedTrip
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval
    public let totalDurationSec: TimeInterval
    public let cumulativeDistancesKm: [Double]
    /// Continuous GPS polyline segments split at telemetry gaps (> 5s), explicit segment boundaries, or invalid coordinates.
    public let routeCoordinateSegments: [[(latitude: Double, longitude: Double)]]

    private let sortedPoints: [TripTrackPoint]
    private let lastValidCoordAtOrBefore: [(Double, Double)?]
    /// Sorted-point indices where a new explicit segment begins (never bridged or interpolated from `index - 1`).
    private let explicitSegmentStartIndices: Set<Int>

    public init(trip: RecordedTrip) {
        self.trip = trip

        // Build explicit boundary timestamps from `trip.segments` (if present and multi-segment).
        var explicitBoundaryStarts = Set<TimeInterval>()
        if let segs = trip.segments, segs.count > 1 {
            for seg in segs.dropFirst() where seg.startedAt.isFinite {
                explicitBoundaryStarts.insert(seg.startedAt)
            }
        }
        var explicitRawIndices = Set<Int>()
        if let segs = trip.segments, segs.count > 1 {
            for seg in segs.dropFirst() where seg.pointStartIndex > 0 {
                explicitRawIndices.insert(seg.pointStartIndex)
            }
        }

        var valid: [TripTrackPoint] = []
        valid.reserveCapacity(trip.trackPoints.count)
        var segStarts = Set<Int>()
        var lastTs: TimeInterval?
        for (rawIdx, p) in trip.trackPoints.enumerated() where p.timestamp.isFinite {
            if let prev = lastTs, p.timestamp <= prev { continue }
            let sortedIdx = valid.count
            if sortedIdx > 0 {
                if explicitRawIndices.contains(rawIdx)
                    || explicitBoundaryStarts.contains(where: { abs($0 - p.timestamp) <= 1e-3 }) {
                    segStarts.insert(sortedIdx)
                }
            }
            lastTs = p.timestamp
            valid.append(p)
        }
        self.sortedPoints = RideTrackCorrection.corrected(valid, breaks: segStarts, separateRuns: false)
        self.explicitSegmentStartIndices = segStarts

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
            let display = sortedPoints[i]
            let isExplicitBreak = segStarts.contains(i)
            if i > 0 {
                let prev = valid[i - 1]
                let dt = p.timestamp - prev.timestamp
                if !isExplicitBreak && dt > 0 && dt <= maxGap {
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
            if display.hasValidCoordinate {
                let c = (display.latitude, display.longitude)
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
    public var pointCount: Int { sortedPoints.count }

    /// Returns the sorted valid track points used by playback.
    public var points: [TripTrackPoint] { sortedPoints }

    public func frame(atElapsed elapsedSec: TimeInterval) -> RidePlaybackFrame {
        let clampedElapsed = min(totalDurationSec, max(0.0, elapsedSec.isFinite ? elapsedSec : 0.0))
        let targetTs = startTimestamp + clampedElapsed
        let maxGap = RideAnalyticsThresholds.default.maxContinuousGapSec
        let hitEps: TimeInterval = 1e-6

        guard !sortedPoints.isEmpty else {
            return makeGapFrame(
                elapsedSec: clampedElapsed, targetTs: targetTs, distanceKm: 0,
                gapDurationSec: totalDurationSec > 0 ? totalDurationSec : nil,
                isSegmentBreak: false,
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
                gapDurationSec: leadingSpan, isSegmentBreak: false,
                lastKnown: nil, altitudeMeters: 0, nearestTrackIndex: 0
            )
        }

        // 3. Trailing missing region (last sample point -> summary end).
        if targetTs > last.timestamp + hitEps {
            let trailingSpan = max(endTimestamp - last.timestamp, targetTs - last.timestamp)
            return makeGapFrame(
                elapsedSec: clampedElapsed, targetTs: targetTs,
                distanceKm: cumulativeDistancesKm[lastIndex],
                gapDurationSec: trailingSpan, isSegmentBreak: false,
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
        let isExplicitBreak = explicitSegmentStartIndices.contains(hi)
        if isExplicitBreak || dt > maxGap {
            return makeGapFrame(
                elapsedSec: clampedElapsed, targetTs: targetTs,
                distanceKm: cumulativeDistancesKm[lo],
                gapDurationSec: dt,
                isSegmentBreak: isExplicitBreak,
                lastKnown: lastValidCoordAtOrBefore[lo],
                altitudeMeters: a.altitudeMeters,
                nearestTrackIndex: lo
            )
        }

        let frac = dt > 0 ? min(1.0, max(0.0, (targetTs - a.timestamp) / dt)) : 0.0
        func lerp(_ x: Double, _ y: Double) -> Double { x + (y - x) * frac }
        func lerpOpt(_ x: Double?, _ y: Double?) -> Double? {
            if let x, let y, x.isFinite, y.isFinite { return lerp(x, y) }
            // Never fabricate across long single-field dropouts
            guard dt <= Self.maxSingleFieldCarryGapSec else { return nil }
            if let x, x.isFinite, frac < 0.5 { return x }
            if let y, y.isFinite, frac >= 0.5 { return y }
            return nil
        }
        func pickOptInt(_ x: Int?, _ y: Int?) -> Int? {
            if let x, let y { return frac < 0.5 ? x : y }
            guard dt <= Self.maxSingleFieldCarryGapSec else { return nil }
            if let x, frac < 0.5 { return x }
            if let y, frac >= 0.5 { return y }
            return nil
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
            guard dt <= Self.maxSingleFieldCarryGapSec else { return 0.0 }
            if a.hasValidSpeed && frac < 0.5 { return a.speedKmh }
            if b.hasValidSpeed && frac >= 0.5 { return b.speedKmh }
            return 0.0
        }()

        let longG: Double = {
            if a.hasValidSpeed && b.hasValidSpeed && dt > 0.05 {
                let dvMs = (b.speedKmh - a.speedKmh) / 3.6
                let g = (dvMs / dt) / 9.80665
                return max(-1.0, min(1.0, g.isFinite ? g : 0.0))
            }
            return 0.0
        }()

        let heading: Double = validCoord ? Self.bearingDegrees(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude) : 0.0
        let validAlt = a.hasValidAltitude || b.hasValidAltitude
        let alt = (a.hasValidAltitude && b.hasValidAltitude)
            ? lerp(a.altitudeMeters, b.altitudeMeters)
            : (a.hasValidAltitude ? a.altitudeMeters : (b.hasValidAltitude ? b.altitudeMeters : 0.0))

        return RidePlaybackFrame(
            elapsedSec: clampedElapsed, totalDurationSec: totalDurationSec,
            timestamp: targetTs, sampleTimestamp: targetTs,
            distanceKm: dist, latitude: lat, longitude: lon, hasValidCoordinate: validCoord,
            lastKnownLatitude: lastKnown?.0,
            lastKnownLongitude: lastKnown?.1,
            isTelemetryGap: false,
            gapDurationSec: nil,
            isSegmentBreak: false,
            speedKmh: interpSpeedKmh,
            powerWatts: lerpOpt(a.powerWatts, b.powerWatts),
            voltageV: lerpOpt(a.voltageV, b.voltageV),
            currentA: lerpOpt(a.currentA, b.currentA),
            socPercent: pickOptInt(a.socPercent, b.socPercent),
            cellDeltaMv: pickOptInt(a.cellDeltaMv, b.cellDeltaMv),
            altitudeMeters: alt,
            hasValidAltitude: validAlt,
            gearRaw: pickOptInt(a.gearRaw, b.gearRaw),
            headingDegrees: heading,
            longitudinalG: longG,
            nearestTrackIndex: nearestIdx
        )
    }

    /// Deterministically reconstructs the rolling historical power waveform window (oldest -> newest)
    /// ending at `elapsedSec`, stopping immediately at any telemetry gap (> 5s), explicit segment break,
    /// or missing power reading. Never bridges across gaps or retains samples from future timestamps.
    public func powerWaveformWindow(
        endingAtElapsed elapsedSec: TimeInterval,
        windowSec: TimeInterval = 15.0,
        sampleStepSec: TimeInterval = PowerWaveformOverlayState.minSampleIntervalSec
    ) -> [Double] {
        let clampedElapsed = min(totalDurationSec, max(0.0, elapsedSec.isFinite ? elapsedSec : 0.0))
        let current = frame(atElapsed: clampedElapsed)
        guard !current.isTelemetryGap, let currentPower = current.powerWatts, currentPower.isFinite else {
            return []
        }

        let step = max(0.1, sampleStepSec)
        let maxCount = PowerWaveformOverlayState.maxSamples
        let effectiveWindow = max(0.0, min(windowSec, Double(maxCount - 1) * step))
        var reversedSamples: [Double] = [currentPower]
        reversedSamples.reserveCapacity(maxCount)

        var backOffset = step
        while reversedSamples.count < maxCount && backOffset <= effectiveWindow + 1e-6 {
            let probeElapsed = clampedElapsed - backOffset
            if probeElapsed < 0 { break }
            let probeFrame = frame(atElapsed: probeElapsed)
            if probeFrame.isTelemetryGap || probeFrame.isSegmentBreak {
                break
            }
            guard let p = probeFrame.powerWatts, p.isFinite else {
                break
            }
            reversedSamples.append(p)
            backOffset += step
        }
        return reversedSamples.reversed()
    }

    /// Deterministically reconstructs recent speed history (oldest -> newest, up to `maxCount` samples)
    /// ending at `elapsedSec`, stopping cleanly at any gap or segment boundary.
    public func speedHistoryWindow(
        endingAtElapsed elapsedSec: TimeInterval,
        maxCount: Int = 60,
        sampleStepSec: TimeInterval = 0.5
    ) -> [Double] {
        let clampedElapsed = min(totalDurationSec, max(0.0, elapsedSec.isFinite ? elapsedSec : 0.0))
        let current = frame(atElapsed: clampedElapsed)
        guard !current.isTelemetryGap else { return [] }

        let limit = max(1, min(60, maxCount))
        let step = max(0.1, sampleStepSec)
        var reversedSpeeds: [Double] = [max(0.0, current.speedKmh)]
        reversedSpeeds.reserveCapacity(limit)

        var backOffset = step
        while reversedSpeeds.count < limit {
            let probeElapsed = clampedElapsed - backOffset
            if probeElapsed < 0 { break }
            let probeFrame = frame(atElapsed: probeElapsed)
            if probeFrame.isTelemetryGap || probeFrame.isSegmentBreak {
                break
            }
            reversedSpeeds.append(max(0.0, probeFrame.speedKmh))
            backOffset += step
        }
        return reversedSpeeds.reversed()
    }

    /// Builds a strictly read-only, isolated `TelemetrySnapshot` for real dashboard theme rendering.
    /// Explicitly sets `isSimulated = true`, `bleConnected = false`, `dashboardConnected = false`, `telemetrySource = .demo`.
    /// During a telemetry gap or segment break, clears live speed/power/battery/GPS/history so stale values are never fabricated.
    public func makeTelemetrySnapshot(for frame: RidePlaybackFrame) -> TelemetrySnapshot {
        let gear: VehicleGearReading = (!frame.isTelemetryGap ? frame.gearRaw : nil)
            .map { VehicleGearReading.fromNinebotRaw($0) } ?? VehicleGearReading()
        let avgSpd = frame.elapsedSec > 1.0 ? (frame.distanceKm / (frame.elapsedSec / 3600.0)) : (frame.isTelemetryGap ? 0.0 : frame.speedKmh)
        let speedHist = frame.isTelemetryGap ? [] : speedHistoryWindow(endingAtElapsed: frame.elapsedSec)
        return TelemetrySnapshot(
            speedKmh: frame.isTelemetryGap ? 0.0 : frame.speedKmh,
            maxSpeedKmh: max(frame.isTelemetryGap ? 0.0 : frame.speedKmh, trip.summary.maxSpeedKmh),
            avgSpeedKmh: avgSpd,
            tripDistanceKm: frame.distanceKm,
            tripDurationSec: frame.elapsedSec,
            altitudeMeters: frame.altitudeMeters,
            hasValidAltitude: frame.hasValidAltitude,
            headingDegrees: frame.isTelemetryGap ? 0.0 : frame.headingDegrees,
            hasGPSFix: !frame.isTelemetryGap && frame.hasValidCoordinate,
            longitudinalG: frame.isTelemetryGap ? 0.0 : frame.longitudinalG,
            telemetrySource: .demo,
            vehiclePowerWatts: frame.isTelemetryGap ? nil : frame.powerWatts,
            peakPowerWatts: trip.summary.peakPowerWatts,
            peakRegenWatts: trip.summary.peakRegenWatts,
            vehicleBatteryPercent: frame.isTelemetryGap ? nil : frame.socPercent,
            vehicleBatteryVoltage: frame.isTelemetryGap ? nil : frame.voltageV,
            batterySourceKind: (!frame.isTelemetryGap && frame.socPercent != nil) ? .vehicleBLE : .none,
            bleConnected: false,
            speedHistory: speedHist,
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

        var heading = 0.0
        var longG = 0.0
        let maxGap = RideAnalyticsThresholds.default.maxContinuousGapSec
        if index > 0 && !explicitSegmentStartIndices.contains(index) {
            let prev = sortedPoints[index - 1]
            let dt = p.timestamp - prev.timestamp
            if dt > 0.05 && dt <= maxGap {
                if prev.hasValidSpeed && p.hasValidSpeed {
                    let g = (((p.speedKmh - prev.speedKmh) / 3.6) / dt) / 9.80665
                    longG = max(-1.0, min(1.0, g.isFinite ? g : 0.0))
                }
                if validCoord && prev.hasValidCoordinate {
                    heading = Self.bearingDegrees(lat1: prev.latitude, lon1: prev.longitude, lat2: p.latitude, lon2: p.longitude)
                }
            }
        }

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
            isSegmentBreak: false,
            speedKmh: p.hasValidSpeed ? max(0.0, p.speedKmh) : 0.0,
            powerWatts: p.powerWatts,
            voltageV: p.voltageV,
            currentA: p.currentA,
            socPercent: p.socPercent,
            cellDeltaMv: p.cellDeltaMv,
            altitudeMeters: p.altitudeMeters,
            hasValidAltitude: p.hasValidAltitude,
            gearRaw: p.gearRaw,
            headingDegrees: heading,
            longitudinalG: longG,
            nearestTrackIndex: index
        )
    }

    private func makeGapFrame(
        elapsedSec: TimeInterval,
        targetTs: TimeInterval,
        distanceKm: Double,
        gapDurationSec: TimeInterval?,
        isSegmentBreak: Bool,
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
            isSegmentBreak: isSegmentBreak,
            speedKmh: 0.0,
            powerWatts: nil,
            voltageV: nil,
            currentA: nil,
            socPercent: nil,
            cellDeltaMv: nil,
            altitudeMeters: altitudeMeters,
            hasValidAltitude: false,
            gearRaw: nil,
            headingDegrees: 0.0,
            longitudinalG: 0.0,
            nearestTrackIndex: nearestTrackIndex
        )
    }

    private static func bearingDegrees(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let phi1 = lat1 * .pi / 180.0
        let phi2 = lat2 * .pi / 180.0
        let dLambda = (lon2 - lon1) * .pi / 180.0
        let y = sin(dLambda) * cos(phi2)
        let x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(dLambda)
        let theta = atan2(y, x) * 180.0 / .pi
        return theta.isFinite ? (theta + 360.0).truncatingRemainder(dividingBy: 360.0) : 0.0
    }
}
