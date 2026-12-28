// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Phase 3: History Statistics & Common Route Analytics

public enum RideHistoryPeriod: Equatable, Sendable {
    case week
    case month
    case year
    case all
    case custom(start: TimeInterval, end: TimeInterval)

    public var displayName: String {
        switch self {
        case .week: return "本周"
        case .month: return "本月"
        case .year: return "今年"
        case .all: return "全部"
        case .custom: return "自定义"
        }
    }
}

public struct RideHistoryFilter: Equatable, Sendable {
    public let vehicleOrTag: String?
    /// REPORT-05: Strict tag-only filter (matches `metadata.tags` ONLY, never `vehicleSnapshotName`).
    public let tag: String?
    /// REPORT-05: Strict vehicle-name-only filter (matches `metadata.vehicleSnapshotName` ONLY, never `tags`).
    public let vehicleName: String?
    public let batteryProfileId: String?

    public init(
        vehicleOrTag: String? = nil,
        tag: String? = nil,
        vehicleName: String? = nil,
        batteryProfileId: String? = nil
    ) {
        self.vehicleOrTag = vehicleOrTag?.isEmpty == true ? nil : vehicleOrTag
        self.tag = tag?.isEmpty == true ? nil : tag
        self.vehicleName = vehicleName?.isEmpty == true ? nil : vehicleName
        self.batteryProfileId = batteryProfileId?.isEmpty == true ? nil : batteryProfileId
    }

    public static let none = RideHistoryFilter()
}

public struct RidePeriodSummary: Codable, Sendable, Equatable {
    public let tripCount: Int
    public let totalDistanceKm: Double
    public let totalDurationSec: TimeInterval
    public let totalConsumedWh: Double
    public let totalRegenWh: Double
    public let totalNetWh: Double
    /// Aggregate Wh/km computed strictly from trips with valid energy (`sum(validNetWh) / sum(validDistanceKm)`).
    public let avgWhPerKm: Double?
    public let avgSpeedKmh: Double?
    public let maxSpeedKmh: Double?
    public let totalElevationGainMeters: Double
    public let estimatedElectricityCostYuan: Double?
}

public struct RidePeriodComparison: Codable, Sendable, Equatable {
    public let distanceDeltaRatio: Double?
    public let durationDeltaRatio: Double?
    public let tripCountDeltaRatio: Double?
    public let avgWhPerKmDeltaRatio: Double?
}

public struct RideCalendarDayBucket: Codable, Sendable, Equatable, Identifiable {
    /// Local calendar day key (`yyyy-MM-dd`).
    public let dayKey: String
    public let dayStartTimestamp: TimeInterval
    public let tripCount: Int
    public let distanceKm: Double
    public let durationSec: TimeInterval
    public let avgWhPerKm: Double?

    public var id: String { dayKey }
}

public struct RideTrendBucket: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let startTimestamp: TimeInterval
    public let tripCount: Int
    public let distanceKm: Double
    public let durationSec: TimeInterval
    public let avgWhPerKm: Double?
}

public struct RidePersonalRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let valueText: String
    public let numericValue: Double
    public let unit: String
    public let tripId: String
    public let achievedAt: TimeInterval
}

public struct RideHistoryStatsReport: Codable, Sendable, Equatable {
    public let current: RidePeriodSummary
    public let previous: RidePeriodSummary?
    public let comparison: RidePeriodComparison?
    public let calendarDays: [RideCalendarDayBucket]
    public let trends: [RideTrendBucket]
    public let personalRecords: [RidePersonalRecord]
    public let matchedTripIds: [String]
}

// MARK: - Common Routes (Manual + Auto-Matched)

public enum RideRouteDirection: String, Codable, Sendable, Equatable {
    case forward
    case reverse
}

public struct RideRouteComparisonEntry: Codable, Sendable, Equatable, Identifiable {
    public let tripId: String
    public let startedAt: TimeInterval
    public let direction: RideRouteDirection
    public let overlapRatio: Double
    public let distanceKm: Double
    public let durationSec: TimeInterval
    public let avgSpeedKmh: Double
    public let avgWhPerKm: Double?
    public let stopCount: Int?
    public let weatherText: String?
    public let ambientTempC: Double?
    public let configTag: String?

    public var id: String { tripId }
}

public struct RideCommonRouteCluster: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let isManual: Bool
    public let representativeTripId: String
    public let startLatitude: Double
    public let startLongitude: Double
    public let endLatitude: Double
    public let endLongitude: Double
    public let medianDistanceKm: Double
    public let entries: [RideRouteComparisonEntry]

    public var rideCount: Int { entries.count }
    public var fastestDurationSec: TimeInterval? { entries.map(\.durationSec).min() }
    public var bestWhPerKm: Double? { entries.compactMap(\.avgWhPerKm).min() }
}

// MARK: - Analyzer

public enum RideHistoryAnalyzer {

    public static func analyze(
        trips: [RecordedTrip],
        period: RideHistoryPeriod = .all,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        filter: RideHistoryFilter = .none,
        metadataByTripId: [String: RideTripSidecarMetadata] = [:],
        electricityPricePerKwh: Double = RideAnalyticsThresholds.default.defaultElectricityPricePerKwh,
        chargingEfficiency: Double = RideAnalyticsThresholds.default.defaultChargingEfficiency
    ) -> RideHistoryStatsReport {
        // Deduplicate by trip id, keeping latest updatedAt/endedAt
        var dedup: [String: RecordedTrip] = [:]
        for t in trips {
            if let existing = dedup[t.id] {
                let existingTs = existing.summary.updatedAt ?? existing.summary.endedAt
                let incomingTs = t.summary.updatedAt ?? t.summary.endedAt
                if incomingTs >= existingTs { dedup[t.id] = t }
            } else {
                dedup[t.id] = t
            }
        }
        let filteredAll = dedup.values.filter { trip in
            let meta = metadataByTripId[trip.id]
            if let strictTag = filter.tag {
                let tags = meta?.tags ?? []
                if !tags.contains(strictTag) { return false }
            }
            if let strictVehicle = filter.vehicleName {
                if (meta?.vehicleSnapshotName ?? "") != strictVehicle { return false }
            }
            if let tag = filter.vehicleOrTag {
                let tags = meta?.tags ?? []
                let veh = meta?.vehicleSnapshotName ?? ""
                if !tags.contains(tag) && veh != tag { return false }
            }
            if let bat = filter.batteryProfileId {
                if meta?.batterySnapshotLabel != bat { return false }
            }
            return true
        }.sorted { $0.summary.startedAt > $1.summary.startedAt }

        let (curRange, prevRange) = resolveDateRanges(period: period, referenceDate: referenceDate, calendar: calendar)
        let curTrips: [RecordedTrip]
        if let curRange {
            curTrips = filteredAll.filter { $0.summary.startedAt >= curRange.lowerBound && $0.summary.startedAt < curRange.upperBound }
        } else {
            curTrips = filteredAll
        }
        let prevTrips: [RecordedTrip]? = prevRange.map { r in
            filteredAll.filter { $0.summary.startedAt >= r.lowerBound && $0.summary.startedAt < r.upperBound }
        }

        let currentSummary = summarize(curTrips, pricePerKwh: electricityPricePerKwh, efficiency: chargingEfficiency)
        let prevSummary = prevTrips.map { summarize($0, pricePerKwh: electricityPricePerKwh, efficiency: chargingEfficiency) }
        let comparison = prevSummary.map { compare(current: currentSummary, previous: $0) }

        return RideHistoryStatsReport(
            current: currentSummary,
            previous: prevSummary,
            comparison: comparison,
            calendarDays: buildCalendarBuckets(curTrips, calendar: calendar),
            trends: buildTrendBuckets(curTrips, period: period, calendar: calendar),
            personalRecords: buildPersonalRecords(curTrips),
            matchedTripIds: curTrips.map(\.id)
        )
    }

    public static func matchCommonRoutes(
        trips: [RecordedTrip],
        manualRoutes: [RideManualRouteDefinition] = [],
        metadataByTripId: [String: RideTripSidecarMetadata] = [:],
        endpointToleranceMeters: Double = 300.0,
        corridorToleranceMeters: Double = 150.0,
        minOverlapRatio: Double = 0.65
    ) -> [RideCommonRouteCluster] {
        // Prepare valid GPS polylines (downsampled to <= 40 evenly spaced samples for fast matching)
        struct PreparedTrack {
            let trip: RecordedTrip
            let coords: [(Double, Double)]
        }
        let prepared: [PreparedTrack] = trips.compactMap { trip in
            let valid = trip.trackPoints.filter { TripGeoMath.isValidCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
            guard valid.count >= 4, trip.summary.distanceKm >= 0.3 else { return nil }
            return PreparedTrack(trip: trip, coords: resampleCoords(valid, targetCount: 36))
        }.sorted { $0.trip.summary.startedAt > $1.trip.summary.startedAt }

        var assignedTripIds: Set<String> = []
        var clusters: [RideCommonRouteCluster] = []

        func makeEntry(_ trip: RecordedTrip, dir: RideRouteDirection, overlap: Double) -> RideRouteComparisonEntry {
            let s = trip.summary
            let whPerKm = validEnergyRate(s)
            return RideRouteComparisonEntry(
                tripId: trip.id, startedAt: s.startedAt, direction: dir, overlapRatio: overlap,
                distanceKm: s.distanceKm, durationSec: s.durationSec, avgSpeedKmh: s.avgSpeedKmh,
                avgWhPerKm: whPerKm, stopCount: nil, weatherText: s.weatherText,
                ambientTempC: s.ambientTempC, configTag: metadataByTripId[trip.id]?.modTag
            )
        }

        // 1. Manual routes first
        for manual in manualRoutes {
            guard let anchor = prepared.first(where: { $0.trip.id == manual.representativeTripId }) else { continue }
            var entries: [RideRouteComparisonEntry] = []
            for cand in prepared {
                if cand.trip.id == anchor.trip.id {
                    entries.append(makeEntry(cand.trip, dir: .forward, overlap: 1.0))
                    assignedTripIds.insert(cand.trip.id)
                } else if let (dir, overlap) = matchPair(
                    anchor: anchor.coords, candidate: cand.coords,
                    endpointTol: endpointToleranceMeters, corridorTol: corridorToleranceMeters, minOverlap: minOverlapRatio
                ) {
                    entries.append(makeEntry(cand.trip, dir: dir, overlap: overlap))
                    assignedTripIds.insert(cand.trip.id)
                }
            }
            if !entries.isEmpty {
                clusters.append(buildCluster(
                    id: manual.id, name: manual.name, isManual: true,
                    anchor: anchor.trip, anchorCoords: anchor.coords, entries: entries
                ))
            }
        }

        // 2. Automatic clustering for remaining unassigned trips (>= 2 matched rides)
        var autoIndex = 1
        for anchor in prepared where !assignedTripIds.contains(anchor.trip.id) {
            var entries: [RideRouteComparisonEntry] = [makeEntry(anchor.trip, dir: .forward, overlap: 1.0)]
            var matchedIds: [String] = [anchor.trip.id]
            for cand in prepared where cand.trip.id != anchor.trip.id && !assignedTripIds.contains(cand.trip.id) {
                if let (dir, overlap) = matchPair(
                    anchor: anchor.coords, candidate: cand.coords,
                    endpointTol: endpointToleranceMeters, corridorTol: corridorToleranceMeters, minOverlap: minOverlapRatio
                ) {
                    entries.append(makeEntry(cand.trip, dir: dir, overlap: overlap))
                    matchedIds.append(cand.trip.id)
                }
            }
            if entries.count >= 2 {
                matchedIds.forEach { assignedTripIds.insert($0) }
                let distStr = String(format: "%.1f km", anchor.trip.summary.distanceKm)
                clusters.append(buildCluster(
                    id: "auto-route-\(anchor.trip.id)", name: "常用路线 #\(autoIndex)（\(distStr)）",
                    isManual: false, anchor: anchor.trip, anchorCoords: anchor.coords, entries: entries
                ))
                autoIndex += 1
            }
        }

        return clusters.sorted { $0.rideCount > $1.rideCount }
    }

    // MARK: - Helpers

    private static func resolveDateRanges(
        period: RideHistoryPeriod, referenceDate: Date, calendar: Calendar
    ) -> (Range<TimeInterval>?, Range<TimeInterval>?) {
        switch period {
        case .all:
            return (nil, nil)
        case .week:
            guard let interval = calendar.dateInterval(of: .weekOfYear, for: referenceDate),
                  let prevStart = calendar.date(byAdding: .weekOfYear, value: -1, to: interval.start) else { return (nil, nil) }
            return (interval.start.timeIntervalSince1970..<interval.end.timeIntervalSince1970,
                    prevStart.timeIntervalSince1970..<interval.start.timeIntervalSince1970)
        case .month:
            guard let interval = calendar.dateInterval(of: .month, for: referenceDate),
                  let prevStart = calendar.date(byAdding: .month, value: -1, to: interval.start) else { return (nil, nil) }
            return (interval.start.timeIntervalSince1970..<interval.end.timeIntervalSince1970,
                    prevStart.timeIntervalSince1970..<interval.start.timeIntervalSince1970)
        case .year:
            guard let interval = calendar.dateInterval(of: .year, for: referenceDate),
                  let prevStart = calendar.date(byAdding: .year, value: -1, to: interval.start) else { return (nil, nil) }
            return (interval.start.timeIntervalSince1970..<interval.end.timeIntervalSince1970,
                    prevStart.timeIntervalSince1970..<interval.start.timeIntervalSince1970)
        case let .custom(start, end):
            let lo = min(start, end), hi = max(start, end)
            let span = max(1.0, hi - lo)
            return (lo..<hi, (lo - span)..<lo)
        }
    }

    private static func validEnergyRate(_ s: CustomTripArchiveSummary) -> Double? {
        if let avg = s.avgWhPerKm, avg.isFinite, avg > 0 { return avg }
        guard s.distanceKm >= 0.1 else { return nil }
        let net = max(0.0, s.consumedWh - s.regenWh)
        if net > 0.01 { return net / s.distanceKm }
        if s.consumedWh > 0.01 { return s.consumedWh / s.distanceKm }
        return nil
    }

    private static func summarize(
        _ trips: [RecordedTrip], pricePerKwh: Double, efficiency: Double
    ) -> RidePeriodSummary {
        var totalDist = 0.0, totalDur = 0.0, totalCons = 0.0, totalRegen = 0.0, totalElev = 0.0
        var energyValidDist = 0.0, energyValidNetWh = 0.0
        var maxSpd: Double?

        for t in trips {
            let s = t.summary
            let dist = max(0.0, s.distanceKm.isFinite ? s.distanceKm : 0.0)
            let dur = max(0.0, s.durationSec.isFinite ? s.durationSec : 0.0)
            let cons = max(0.0, s.consumedWh.isFinite ? s.consumedWh : 0.0)
            let reg = max(0.0, s.regenWh.isFinite ? s.regenWh : 0.0)
            totalDist += dist; totalDur += dur; totalCons += cons; totalRegen += reg
            if let g = s.elevationGainMeters, g.isFinite, g > 0 { totalElev += g }
            if s.maxSpeedKmh.isFinite, s.maxSpeedKmh > 0 { maxSpd = max(maxSpd ?? 0.0, s.maxSpeedKmh) }
            if dist >= 0.1, (cons > 0.01 || reg > 0.01) {
                energyValidDist += dist
                energyValidNetWh += (cons - reg)
            }
        }
        let totalNet = totalCons - totalRegen
        let avgWhPerKm = (energyValidDist >= 0.1 && energyValidNetWh > 0.01) ? (energyValidNetWh / energyValidDist) : nil
        let avgSpd = totalDur > 0 ? (totalDist / (totalDur / 3600.0)) : nil
        let eff = min(1.0, max(0.1, efficiency.isFinite ? efficiency : 0.88))
        let cost = energyValidDist > 0 ? ((max(0.0, energyValidNetWh) / 1000.0) / eff * max(0.0, pricePerKwh)) : nil

        return RidePeriodSummary(
            tripCount: trips.count, totalDistanceKm: totalDist, totalDurationSec: totalDur,
            totalConsumedWh: totalCons, totalRegenWh: totalRegen, totalNetWh: totalNet,
            avgWhPerKm: avgWhPerKm, avgSpeedKmh: avgSpd, maxSpeedKmh: maxSpd,
            totalElevationGainMeters: totalElev, estimatedElectricityCostYuan: cost
        )
    }

    private static func compare(current: RidePeriodSummary, previous: RidePeriodSummary) -> RidePeriodComparison {
        func ratio(_ cur: Double, _ prev: Double) -> Double? { prev > 1e-6 ? (cur - prev) / prev : nil }
        let whRatio: Double? = {
            guard let c = current.avgWhPerKm, let p = previous.avgWhPerKm, p > 1e-6 else { return nil }
            return (c - p) / p
        }()
        return RidePeriodComparison(
            distanceDeltaRatio: ratio(current.totalDistanceKm, previous.totalDistanceKm),
            durationDeltaRatio: ratio(current.totalDurationSec, previous.totalDurationSec),
            tripCountDeltaRatio: ratio(Double(current.tripCount), Double(previous.tripCount)),
            avgWhPerKmDeltaRatio: whRatio
        )
    }

    private static func buildCalendarBuckets(_ trips: [RecordedTrip], calendar: Calendar) -> [RideCalendarDayBucket] {
        let df = DateFormatter()
        df.calendar = calendar; df.timeZone = calendar.timeZone; df.dateFormat = "yyyy-MM-dd"
        var grouped: [String: [RecordedTrip]] = [:]
        for t in trips {
            let key = df.string(from: Date(timeIntervalSince1970: t.summary.startedAt))
            grouped[key, default: []].append(t)
        }
        return grouped.compactMap { key, list in
            guard let first = list.first else { return nil }
            let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: first.summary.startedAt)).timeIntervalSince1970
            let sum = summarize(list, pricePerKwh: 0, efficiency: 0.88)
            return RideCalendarDayBucket(
                dayKey: key, dayStartTimestamp: dayStart, tripCount: list.count,
                distanceKm: sum.totalDistanceKm, durationSec: sum.totalDurationSec, avgWhPerKm: sum.avgWhPerKm
            )
        }.sorted { $0.dayStartTimestamp < $1.dayStartTimestamp }
    }

    private static func buildTrendBuckets(_ trips: [RecordedTrip], period: RideHistoryPeriod, calendar: Calendar) -> [RideTrendBucket] {
        let byMonth = (period == .year || period == .all)
        let df = DateFormatter()
        df.calendar = calendar; df.timeZone = calendar.timeZone
        df.dateFormat = byMonth ? "yyyy-MM" : "MM-dd"
        let keyDf = DateFormatter()
        keyDf.calendar = calendar; keyDf.timeZone = calendar.timeZone
        keyDf.dateFormat = byMonth ? "yyyy-MM" : "yyyy-MM-dd"

        var grouped: [String: (label: String, ts: TimeInterval, list: [RecordedTrip])] = [:]
        for t in trips {
            let date = Date(timeIntervalSince1970: t.summary.startedAt)
            let k = keyDf.string(from: date)
            if var existing = grouped[k] {
                existing.list.append(t); grouped[k] = existing
            } else {
                let startTs = calendar.startOfDay(for: date).timeIntervalSince1970
                grouped[k] = (df.string(from: date), startTs, [t])
            }
        }
        return grouped.map { k, v in
            let sum = summarize(v.list, pricePerKwh: 0, efficiency: 0.88)
            return RideTrendBucket(
                id: k, label: v.label, startTimestamp: v.ts, tripCount: v.list.count,
                distanceKm: sum.totalDistanceKm, durationSec: sum.totalDurationSec, avgWhPerKm: sum.avgWhPerKm
            )
        }.sorted { $0.startTimestamp < $1.startTimestamp }
    }

    private static func buildPersonalRecords(_ trips: [RecordedTrip]) -> [RidePersonalRecord] {
        guard !trips.isEmpty else { return [] }
        var records: [RidePersonalRecord] = []
        if let longest = trips.max(by: { $0.summary.distanceKm < $1.summary.distanceKm }), longest.summary.distanceKm > 0 {
            records.append(RidePersonalRecord(
                id: "longest_distance", title: "最长单次里程",
                valueText: String(format: "%.2f km", longest.summary.distanceKm),
                numericValue: longest.summary.distanceKm, unit: "km",
                tripId: longest.id, achievedAt: longest.summary.startedAt
            ))
        }
        if let fastest = trips.max(by: { $0.summary.maxSpeedKmh < $1.summary.maxSpeedKmh }), fastest.summary.maxSpeedKmh > 0 {
            records.append(RidePersonalRecord(
                id: "highest_speed", title: "历史最高车速",
                valueText: String(format: "%.1f km/h", fastest.summary.maxSpeedKmh),
                numericValue: fastest.summary.maxSpeedKmh, unit: "km/h",
                tripId: fastest.id, achievedAt: fastest.summary.startedAt
            ))
        }
        if let peakP = trips.max(by: { $0.summary.peakPowerWatts < $1.summary.peakPowerWatts }), peakP.summary.peakPowerWatts > 0 {
            records.append(RidePersonalRecord(
                id: "highest_power", title: "最高输出功率",
                valueText: "\(Int(peakP.summary.peakPowerWatts.rounded())) W",
                numericValue: peakP.summary.peakPowerWatts, unit: "W",
                tripId: peakP.id, achievedAt: peakP.summary.startedAt
            ))
        }
        let energyQualified = trips.compactMap { t -> (RecordedTrip, Double)? in
            guard t.summary.distanceKm >= 1.0, let wh = validEnergyRate(t.summary) else { return nil }
            return (t, wh)
        }
        if let bestEff = energyQualified.min(by: { $0.1 < $1.1 }) {
            records.append(RidePersonalRecord(
                id: "lowest_wh_per_km", title: "最低每公里能耗（行程 ≥1 km）",
                valueText: String(format: "%.1f Wh/km", bestEff.1),
                numericValue: bestEff.1, unit: "Wh/km",
                tripId: bestEff.0.id, achievedAt: bestEff.0.summary.startedAt
            ))
        }
        if let longestDur = trips.max(by: { $0.summary.durationSec < $1.summary.durationSec }), longestDur.summary.durationSec > 0 {
            let mins = Int((longestDur.summary.durationSec / 60.0).rounded())
            records.append(RidePersonalRecord(
                id: "longest_duration", title: "最长骑行时长",
                valueText: "\(mins) 分钟", numericValue: longestDur.summary.durationSec,
                unit: "s", tripId: longestDur.id, achievedAt: longestDur.summary.startedAt
            ))
        }
        if let topClimb = trips.compactMap({ t -> (RecordedTrip, Double)? in
            guard let g = t.summary.elevationGainMeters, g > 0 else { return nil }
            return (t, g)
        }).max(by: { $0.1 < $1.1 }) {
            records.append(RidePersonalRecord(
                id: "max_elevation_gain", title: "最大单次爬升",
                valueText: String(format: "+%.0f m", topClimb.1),
                numericValue: topClimb.1, unit: "m",
                tripId: topClimb.0.id, achievedAt: topClimb.0.summary.startedAt
            ))
        }
        return records
    }

    private static func resampleCoords(_ points: [TripTrackPoint], targetCount: Int) -> [(Double, Double)] {
        guard points.count > targetCount else { return points.map { ($0.latitude, $0.longitude) } }
        let n = points.count
        return (0..<targetCount).map { i in
            let idx = min(n - 1, Int(Double(i) * Double(n - 1) / Double(targetCount - 1)))
            return (points[idx].latitude, points[idx].longitude)
        }
    }

    private static func matchPair(
        anchor: [(Double, Double)], candidate: [(Double, Double)],
        endpointTol: Double, corridorTol: Double, minOverlap: Double
    ) -> (RideRouteDirection, Double)? {
        guard let aStart = anchor.first, let aEnd = anchor.last,
              let cStart = candidate.first, let cEnd = candidate.last else { return nil }
        let fwdStart = TripGeoMath.haversineMeters(lat1: aStart.0, lon1: aStart.1, lat2: cStart.0, lon2: cStart.1)
        let fwdEnd = TripGeoMath.haversineMeters(lat1: aEnd.0, lon1: aEnd.1, lat2: cEnd.0, lon2: cEnd.1)
        let revStart = TripGeoMath.haversineMeters(lat1: aStart.0, lon1: aStart.1, lat2: cEnd.0, lon2: cEnd.1)
        let revEnd = TripGeoMath.haversineMeters(lat1: aEnd.0, lon1: aEnd.1, lat2: cStart.0, lon2: cStart.1)

        let dir: RideRouteDirection
        if fwdStart <= endpointTol && fwdEnd <= endpointTol {
            dir = .forward
        } else if revStart <= endpointTol && revEnd <= endpointTol {
            dir = .reverse
        } else {
            return nil
        }

        // Bidirectional corridor overlap
        func coverage(_ src: [(Double, Double)], against dst: [(Double, Double)]) -> Double {
            guard !src.isEmpty else { return 0.0 }
            var hits = 0
            for p in src {
                if dst.contains(where: { TripGeoMath.haversineMeters(lat1: p.0, lon1: p.1, lat2: $0.0, lon2: $0.1) <= corridorTol }) {
                    hits += 1
                }
            }
            return Double(hits) / Double(src.count)
        }
        let overlap = min(coverage(anchor, against: candidate), coverage(candidate, against: anchor))
        return overlap >= minOverlap ? (dir, overlap) : nil
    }

    private static func buildCluster(
        id: String, name: String, isManual: Bool,
        anchor: RecordedTrip, anchorCoords: [(Double, Double)], entries: [RideRouteComparisonEntry]
    ) -> RideCommonRouteCluster {
        let sortedDists = entries.map(\.distanceKm).sorted()
        let median = sortedDists[sortedDists.count / 2]
        return RideCommonRouteCluster(
            id: id, name: name, isManual: isManual, representativeTripId: anchor.id,
            startLatitude: anchorCoords.first?.0 ?? 0, startLongitude: anchorCoords.first?.1 ?? 0,
            endLatitude: anchorCoords.last?.0 ?? 0, endLongitude: anchorCoords.last?.1 ?? 0,
            medianDistanceKm: median, entries: entries.sorted { $0.startedAt > $1.startedAt }
        )
    }
}
