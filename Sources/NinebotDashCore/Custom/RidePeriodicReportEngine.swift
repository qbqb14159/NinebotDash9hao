// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// MARK: - Periodic Report Key & Calendar Utilities (ISO-8601 Monday-First Cross-Platform Parity)

public enum RideReportPeriodKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case week
    case month
    case year

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .week: return "周报"
        case .month: return "月报"
        case .year: return "年报"
        }
    }
}

public struct RideReportPeriodKey: Codable, Hashable, Sendable, Identifiable, Comparable {
    public let kind: RideReportPeriodKind
    /// Calendar year (for `.month`/`.year`) or ISO week-numbering year (for `.week`).
    public let year: Int
    /// 1...12 for `.month`, ISO week 1...53 for `.week`, 1 for `.year`.
    public let ordinal: Int

    public init(kind: RideReportPeriodKind, year: Int, ordinal: Int) {
        self.kind = kind
        self.year = year
        self.ordinal = ordinal
    }

    public var id: String {
        switch kind {
        case .week: return String(format: "%04d-W%02d", year, ordinal)
        case .month: return String(format: "%04d-%02d", year, ordinal)
        case .year: return String(format: "%04d", year)
        }
    }

    public var title: String {
        switch kind {
        case .week: return "\(year) 年第 \(ordinal) 周"
        case .month: return "\(year) 年 \(ordinal) 月"
        case .year: return "\(year) 年报"
        }
    }

    public static func < (lhs: RideReportPeriodKey, rhs: RideReportPeriodKey) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        return lhs.ordinal < rhs.ordinal
    }

    /// Creates a canonical ISO-8601 calendar (Monday first weekday, min 4 days in first week) preserving `timeZone`.
    public static func isoCalendar(timeZone: TimeZone = .current) -> Calendar {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = timeZone
        cal.firstWeekday = 2 // Monday
        cal.minimumDaysInFirstWeek = 4
        return cal
    }

    public static func from(date: Date, kind: RideReportPeriodKind, timeZone: TimeZone = .current) -> RideReportPeriodKey {
        let cal = isoCalendar(timeZone: timeZone)
        switch kind {
        case .week:
            let y = cal.component(.yearForWeekOfYear, from: date)
            let w = cal.component(.weekOfYear, from: date)
            return RideReportPeriodKey(kind: .week, year: y, ordinal: w)
        case .month:
            let y = cal.component(.year, from: date)
            let m = cal.component(.month, from: date)
            return RideReportPeriodKey(kind: .month, year: y, ordinal: m)
        case .year:
            let y = cal.component(.year, from: date)
            return RideReportPeriodKey(kind: .year, year: y, ordinal: 1)
        }
    }

    public func dateInterval(timeZone: TimeZone = .current) -> DateInterval? {
        let cal = Self.isoCalendar(timeZone: timeZone)
        switch kind {
        case .week:
            var comps = DateComponents()
            comps.yearForWeekOfYear = year
            comps.weekOfYear = ordinal
            comps.weekday = 2 // Monday
            guard let start = cal.date(from: comps),
                  let end = cal.date(byAdding: .day, value: 7, to: start) else {
                return nil
            }
            return DateInterval(start: start, end: end)
        case .month:
            var comps = DateComponents()
            comps.year = year
            comps.month = ordinal
            comps.day = 1
            guard let start = cal.date(from: comps),
                  let end = cal.date(byAdding: .month, value: 1, to: start) else {
                return nil
            }
            return DateInterval(start: start, end: end)
        case .year:
            var comps = DateComponents()
            comps.year = year
            comps.month = 1
            comps.day = 1
            guard let start = cal.date(from: comps),
                  let end = cal.date(byAdding: .year, value: 1, to: start) else {
                return nil
            }
            return DateInterval(start: start, end: end)
        }
    }

    public func previousKey(timeZone: TimeZone = .current) -> RideReportPeriodKey? {
        let cal = Self.isoCalendar(timeZone: timeZone)
        guard let interval = dateInterval(timeZone: timeZone) else { return nil }
        let prevDate: Date?
        switch kind {
        case .week:
            prevDate = cal.date(byAdding: .day, value: -7, to: interval.start)
        case .month:
            prevDate = cal.date(byAdding: .month, value: -1, to: interval.start)
        case .year:
            prevDate = cal.date(byAdding: .year, value: -1, to: interval.start)
        }
        return prevDate.map { Self.from(date: $0, kind: kind, timeZone: timeZone) }
    }

    public func nextKey(timeZone: TimeZone = .current) -> RideReportPeriodKey? {
        let cal = Self.isoCalendar(timeZone: timeZone)
        guard let interval = dateInterval(timeZone: timeZone) else { return nil }
        let nextDate: Date?
        switch kind {
        case .week:
            nextDate = cal.date(byAdding: .day, value: 7, to: interval.start)
        case .month:
            nextDate = cal.date(byAdding: .month, value: 1, to: interval.start)
        case .year:
            nextDate = cal.date(byAdding: .year, value: 1, to: interval.start)
        }
        return nextDate.map { Self.from(date: $0, kind: kind, timeZone: timeZone) }
    }

    public func dateRangeText(timeZone: TimeZone = .current) -> String {
        guard let interval = dateInterval(timeZone: timeZone) else { return id }
        let cal = Self.isoCalendar(timeZone: timeZone)
        let inclusiveEnd = cal.date(byAdding: .second, value: -1, to: interval.end) ?? interval.end
        let df = DateFormatter()
        df.calendar = cal
        df.timeZone = timeZone
        df.dateFormat = (kind == .year) ? "yyyy/MM/dd" : "MM/dd"
        return "\(df.string(from: interval.start))–\(df.string(from: inclusiveEnd))"
    }
}

// MARK: - Periodic Report Output Models

public struct RidePeriodicReportIndexItem: Codable, Sendable, Equatable, Identifiable {
    public let periodKey: RideReportPeriodKey
    public let dateRangeText: String
    public let tripCount: Int
    public let activeDays: Int
    public let totalDistanceKm: Double
    public let isCurrentPeriod: Bool

    public var id: String { periodKey.id }
}

public enum RideTimeOfDaySlot: String, CaseIterable, Codable, Sendable, Identifiable {
    case morningCommute = "morning"   // 06:00 - 10:00
    case daytime = "daytime"          // 10:00 - 16:00
    case eveningCommute = "evening"   // 16:00 - 21:00
    case night = "night"              // 21:00 - 06:00

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .morningCommute: return "早间 (06–10点)"
        case .daytime: return "日间 (10–16点)"
        case .eveningCommute: return "晚间 (16–21点)"
        case .night: return "夜间 (21–06点)"
        }
    }

    public static func from(hour: Int) -> RideTimeOfDaySlot {
        switch hour {
        case 6..<10: return .morningCommute
        case 10..<16: return .daytime
        case 16..<21: return .eveningCommute
        default: return .night
        }
    }
}

public struct RideTimeOfDayBucket: Codable, Sendable, Equatable, Identifiable {
    public let slot: RideTimeOfDaySlot
    public let tripCount: Int
    public let distanceKm: Double
    public let ratio: Double

    public var id: String { slot.rawValue }
}

public struct RidePeriodicEnergyCostSummary: Codable, Sendable, Equatable {
    public let totalConsumedWh: Double
    public let totalRegenWh: Double
    public let totalNetWh: Double
    public let avgWhPerKm: Double?
    public let regenRatioPercent: Double?
    public let regenEquivalentKm: Double?
    public let batterySideCostYuan: Double?
    public let gridSideCostYuan: Double?
    public let electricityPricePerKwh: Double
    public let chargingEfficiency: Double
}

public struct RidePeriodicComparison: Codable, Sendable, Equatable {
    public let distanceDeltaRatio: Double?
    public let activeDaysDeltaRatio: Double?
    public let durationDeltaRatio: Double?
    public let tripCountDeltaRatio: Double?
    public let avgWhPerKmDeltaRatio: Double?
    public let regenWhDeltaRatio: Double?
    public let gridCostDeltaRatio: Double?
}

public struct RideBatteryUsageEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let deviceUUID: String?
    public let isUnbound: Bool
    public let tripCount: Int
    public let distanceKm: Double
    public let distanceShareRatio: Double
    public let dischargedWh: Double
    public let maxCellDeltaMv: Int?
    public let maxCellTempC: Double?
    public let maxMosTempC: Double?
}

public struct RidePeriodicBatteryUsageSummary: Codable, Sendable, Equatable {
    public let batteries: [RideBatteryUsageEntry]
    public let maxCellDeltaMv: Int?
    public let maxCellTempC: Double?
    public let maxMosTempC: Double?
    public let weakCellAlertCount: Int
    public let cellDeltaSpikeCount: Int
    public let highTempAlertCount: Int
    public let equivalentFullCycles: Double?
    public let cycleNote: String
}

public struct RidePeriodicPersonalRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let valueText: String
    public let numericValue: Double
    public let unit: String
    public let tripId: String?
    public let achievedAt: TimeInterval
    public let isAllTimePR: Bool
}

public struct RideFootprintCoord: Codable, Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct RidePeriodicFootprintTrack: Codable, Sendable, Equatable, Identifiable {
    public let tripId: String
    /// REPORT-07: Disconnected visible polyline segments after privacy masking (never reconnected across masked regions).
    public let segments: [[RideFootprintCoord]]

    public var id: String { tripId }

    /// Flattened coordinates across all visible segments (for bounding-box / point-count compatibility).
    public var points: [RideFootprintCoord] {
        segments.flatMap { $0 }
    }

    public init(tripId: String, segments: [[RideFootprintCoord]]) {
        self.tripId = tripId
        self.segments = segments.filter { $0.count >= 2 }
    }

    public init(tripId: String, points: [RideFootprintCoord]) {
        self.tripId = tripId
        self.segments = points.count >= 2 ? [points] : []
    }
}

public struct RidePeriodicFootprintSummary: Codable, Sendable, Equatable {
    public let tracks: [RidePeriodicFootprintTrack]
    public let includedTripCount: Int
    public let privacyMaskedHiddenCount: Int
    public let minLatitude: Double?
    public let maxLatitude: Double?
    public let minLongitude: Double?
    public let maxLongitude: Double?

    public var totalPointCount: Int {
        tracks.reduce(0) { sum, track in
            sum + track.segments.reduce(0) { $0 + $1.count }
        }
    }
}

public struct RidePeriodicReport: Codable, Sendable, Equatable {
    public let periodKey: RideReportPeriodKey
    public let dateRangeText: String
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval
    public let totalDaysInPeriod: Int
    public let elapsedDaysInPeriod: Int
    public let isInProgress: Bool

    public let summary: RidePeriodSummary
    public let previousSummary: RidePeriodSummary?
    public let activeRidingDays: Int
    public let previousActiveRidingDays: Int?
    public let longestStreakDays: Int
    public let timeOfDayBuckets: [RideTimeOfDayBucket]

    public let energyAndCost: RidePeriodicEnergyCostSummary
    public let comparison: RidePeriodicComparison?
    public let calendarDays: [RideCalendarDayBucket]
    public let trends: [RideTrendBucket]
    public let batteryUsage: RidePeriodicBatteryUsageSummary
    public let personalRecords: [RidePeriodicPersonalRecord]
    public let footprint: RidePeriodicFootprintSummary
    public let matchedTripIds: [String]
}

// MARK: - Periodic Report Engine

public enum RidePeriodicReportEngine {
    public static let minDistanceForBestEfficiencyPRKm: Double = 3.0
    public static let maxFootprintTracks: Int = 40
    public static let maxPointsPerFootprintTrack: Int = 60

    /// Enumerates all historical periods containing at least one matching trip (plus current period), newest first.
    /// Strictly inspects lightweight `summary` metadata only (never touches `trackPoints`).
    public static func availablePeriods(
        trips: [RecordedTrip],
        kind: RideReportPeriodKind,
        filter: RideHistoryFilter = .none,
        metadataByTripId: [String: RideTripSidecarMetadata] = [:],
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [RidePeriodicReportIndexItem] {
        let cal = RideReportPeriodKey.isoCalendar(timeZone: timeZone)
        let filtered = deduplicateAndFilter(trips: trips, filter: filter, metadataByTripId: metadataByTripId)
        let currentKey = RideReportPeriodKey.from(date: referenceDate, kind: kind, timeZone: timeZone)

        let dayDf = DateFormatter()
        dayDf.calendar = cal
        dayDf.timeZone = timeZone
        dayDf.dateFormat = "yyyy-MM-dd"

        var grouped: [RideReportPeriodKey: (tripCount: Int, days: Set<String>, distKm: Double)] = [:]
        for t in filtered {
            let date = Date(timeIntervalSince1970: t.summary.startedAt)
            let key = RideReportPeriodKey.from(date: date, kind: kind, timeZone: timeZone)
            let dayStr = dayDf.string(from: date)
            let dist = (t.summary.distanceKm.isFinite && t.summary.distanceKm > 0) ? t.summary.distanceKm : 0.0
            var entry = grouped[key] ?? (0, [], 0.0)
            entry.tripCount += 1
            entry.days.insert(dayStr)
            entry.distKm += dist
            grouped[key] = entry
        }

        if grouped[currentKey] == nil {
            grouped[currentKey] = (0, [], 0.0)
        }

        return grouped.keys.sorted(by: >).map { key in
            let stats = grouped[key] ?? (0, [], 0.0)
            return RidePeriodicReportIndexItem(
                periodKey: key,
                dateRangeText: key.dateRangeText(timeZone: timeZone),
                tripCount: stats.tripCount,
                activeDays: stats.days.count,
                totalDistanceKm: stats.distKm,
                isCurrentPeriod: key == currentKey
            )
        }
    }

    /// Generates a full local periodic report (week / month / year) reusing `RideHistoryAnalyzer` and `RideProAnalyzer`.
    public static func generateReport(
        trips: [RecordedTrip],
        periodKey: RideReportPeriodKey,
        filter: RideHistoryFilter = .none,
        metadataByTripId: [String: RideTripSidecarMetadata] = [:],
        electricityPricePerKwh: Double = RideAnalyticsThresholds.default.defaultElectricityPricePerKwh,
        chargingEfficiency: Double = RideAnalyticsThresholds.default.defaultChargingEfficiency,
        enableElectricityCost: Bool = true,
        includeFootprint: Bool = true,
        maskFootprintStartEnd: Bool = true,
        privacyPolicy: PrivacyMaskingPolicy? = nil,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> RidePeriodicReport {
        let cal = RideReportPeriodKey.isoCalendar(timeZone: timeZone)
        let interval = periodKey.dateInterval(timeZone: timeZone) ?? DateInterval(start: referenceDate, duration: 86400)
        let startTs = interval.start.timeIntervalSince1970
        let endTs = interval.end.timeIntervalSince1970

        let filteredAll = deduplicateAndFilter(trips: trips, filter: filter, metadataByTripId: metadataByTripId)
        let curTrips = filteredAll.filter { $0.summary.startedAt >= startTs && $0.summary.startedAt < endTs }

        let prevInterval = periodKey.previousKey(timeZone: timeZone)?.dateInterval(timeZone: timeZone)
        let prevTrips: [RecordedTrip]? = prevInterval.map { pInt in
            let pStart = pInt.start.timeIntervalSince1970
            let pEnd = pInt.end.timeIntervalSince1970
            return filteredAll.filter { $0.summary.startedAt >= pStart && $0.summary.startedAt < pEnd }
        }

        // Reuse RideHistoryAnalyzer for canonical summary & calendar buckets
        let historyReport = RideHistoryAnalyzer.analyze(
            trips: curTrips,
            period: .custom(start: startTs, end: endTs),
            referenceDate: referenceDate,
            calendar: cal,
            filter: .none,
            metadataByTripId: metadataByTripId,
            electricityPricePerKwh: enableElectricityCost ? electricityPricePerKwh : 0.0,
            chargingEfficiency: chargingEfficiency
        )

        let prevHistoryReport: RideHistoryStatsReport? = prevTrips.map { pt in
            let pStart = prevInterval?.start.timeIntervalSince1970 ?? (startTs - (endTs - startTs))
            let pEnd = prevInterval?.end.timeIntervalSince1970 ?? startTs
            return RideHistoryAnalyzer.analyze(
                trips: pt,
                period: .custom(start: pStart, end: pEnd),
                referenceDate: referenceDate,
                calendar: cal,
                filter: .none,
                metadataByTripId: metadataByTripId,
                electricityPricePerKwh: enableElectricityCost ? electricityPricePerKwh : 0.0,
                chargingEfficiency: chargingEfficiency
            )
        }

        let curSummary = historyReport.current
        let prevSummary = prevHistoryReport?.current

        let totalDays = max(1, cal.dateComponents([.day], from: interval.start, to: interval.end).day ?? 1)
        let nowTs = referenceDate.timeIntervalSince1970
        let isInProgress = nowTs >= startTs && nowTs < endTs
        let elapsedDays: Int = {
            if nowTs < startTs { return 0 }
            if nowTs >= endTs { return totalDays }
            let diff = cal.dateComponents([.day], from: interval.start, to: referenceDate).day ?? 0
            return min(totalDays, max(1, diff + 1))
        }()

        let activeDays = historyReport.calendarDays.count
        let prevActiveDays = prevHistoryReport?.calendarDays.count
        let longestStreak = computeLongestStreak(calendarDays: historyReport.calendarDays, calendar: cal)
        let timeBuckets = computeTimeOfDayBuckets(trips: curTrips, calendar: cal)

        let energyCost = buildEnergyCostSummary(
            trips: curTrips,
            summary: curSummary,
            pricePerKwh: electricityPricePerKwh,
            chargingEfficiency: chargingEfficiency,
            enabled: enableElectricityCost
        )
        let prevEnergyCost: RidePeriodicEnergyCostSummary? = {
            guard let pt = prevTrips, let ps = prevSummary else { return nil }
            return buildEnergyCostSummary(
                trips: pt,
                summary: ps,
                pricePerKwh: electricityPricePerKwh,
                chargingEfficiency: chargingEfficiency,
                enabled: enableElectricityCost
            )
        }()

        let comparison: RidePeriodicComparison? = prevSummary.map { prev in
            RidePeriodicComparison(
                distanceDeltaRatio: deltaRatio(curSummary.totalDistanceKm, prev.totalDistanceKm),
                activeDaysDeltaRatio: prevActiveDays.flatMap { deltaRatio(Double(activeDays), Double($0)) },
                durationDeltaRatio: deltaRatio(curSummary.totalDurationSec, prev.totalDurationSec),
                tripCountDeltaRatio: deltaRatio(Double(curSummary.tripCount), Double(prev.tripCount)),
                avgWhPerKmDeltaRatio: {
                    guard let c = curSummary.avgWhPerKm, let p = prev.avgWhPerKm else { return nil }
                    return deltaRatio(c, p)
                }(),
                regenWhDeltaRatio: deltaRatio(curSummary.totalRegenWh, prev.totalRegenWh),
                gridCostDeltaRatio: {
                    guard let c = energyCost.gridSideCostYuan, let p = prevEnergyCost?.gridSideCostYuan else { return nil }
                    return deltaRatio(c, p)
                }()
            )
        }

        let trends = buildCompleteTrendBuckets(
            trips: curTrips,
            periodKey: periodKey,
            interval: interval,
            calendar: cal
        )

        let batteryUsage = buildBatteryUsage(
            trips: curTrips,
            metadataByTripId: metadataByTripId,
            selectedBatteryLabel: filter.batteryProfileId
        )

        let personalRecords = buildPersonalRecords(
            periodTrips: curTrips,
            allTrips: filteredAll,
            calendarDays: historyReport.calendarDays,
            calendar: cal
        )

        let effectivePrivacyPolicy = privacyPolicy ?? PrivacyMaskingPolicy(
            maskStartEndRegion: maskFootprintStartEnd,
            startEndRadiusMeters: 300.0,
            customZones: []
        )
        let footprint: RidePeriodicFootprintSummary = includeFootprint
            ? buildFootprint(trips: curTrips, privacyPolicy: effectivePrivacyPolicy)
            : RidePeriodicFootprintSummary(
                tracks: [],
                includedTripCount: 0,
                privacyMaskedHiddenCount: 0,
                minLatitude: nil,
                maxLatitude: nil,
                minLongitude: nil,
                maxLongitude: nil
            )

        return RidePeriodicReport(
            periodKey: periodKey,
            dateRangeText: periodKey.dateRangeText(timeZone: timeZone),
            startTimestamp: startTs,
            endTimestamp: endTs,
            totalDaysInPeriod: totalDays,
            elapsedDaysInPeriod: elapsedDays,
            isInProgress: isInProgress,
            summary: curSummary,
            previousSummary: prevSummary,
            activeRidingDays: activeDays,
            previousActiveRidingDays: prevActiveDays,
            longestStreakDays: longestStreak,
            timeOfDayBuckets: timeBuckets,
            energyAndCost: energyCost,
            comparison: comparison,
            calendarDays: historyReport.calendarDays,
            trends: trends,
            batteryUsage: batteryUsage,
            personalRecords: personalRecords,
            footprint: footprint,
            matchedTripIds: curTrips.map(\.id)
        )
    }

    // MARK: - Helpers

    private static func deduplicateAndFilter(
        trips: [RecordedTrip],
        filter: RideHistoryFilter,
        metadataByTripId: [String: RideTripSidecarMetadata]
    ) -> [RecordedTrip] {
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
        return dedup.values.filter { trip in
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
                let normLabel = RideBatterySnapshotResolver.normalizedLabel(meta?.batterySnapshotLabel)
                let normUUID = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID)
                if normLabel != bat && normUUID != bat.uppercased() { return false }
            }
            return true
        }.sorted { $0.summary.startedAt > $1.summary.startedAt }
    }

    private static func deltaRatio(_ cur: Double, _ prev: Double) -> Double? {
        guard cur.isFinite, prev.isFinite, prev > 1e-6 else { return nil }
        return (cur - prev) / prev
    }

    private static func computeLongestStreak(calendarDays: [RideCalendarDayBucket], calendar: Calendar) -> Int {
        guard !calendarDays.isEmpty else { return 0 }
        let sortedDates = calendarDays
            .map { calendar.startOfDay(for: Date(timeIntervalSince1970: $0.dayStartTimestamp)) }
            .sorted()
        var best = 1
        var current = 1
        for i in 1..<sortedDates.count {
            let diff = calendar.dateComponents([.day], from: sortedDates[i - 1], to: sortedDates[i]).day ?? 0
            if diff == 1 {
                current += 1
                best = max(best, current)
            } else if diff > 1 {
                current = 1
            }
        }
        return best
    }

    private static func computeTimeOfDayBuckets(trips: [RecordedTrip], calendar: Calendar) -> [RideTimeOfDayBucket] {
        var counts: [RideTimeOfDaySlot: Int] = [:]
        var dists: [RideTimeOfDaySlot: Double] = [:]
        for t in trips {
            let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: t.summary.startedAt))
            let slot = RideTimeOfDaySlot.from(hour: hour)
            counts[slot, default: 0] += 1
            let dist = (t.summary.distanceKm.isFinite && t.summary.distanceKm > 0) ? t.summary.distanceKm : 0.0
            dists[slot, default: 0.0] += dist
        }
        let total = max(1, trips.count)
        return RideTimeOfDaySlot.allCases.map { slot in
            let c = counts[slot] ?? 0
            return RideTimeOfDayBucket(
                slot: slot,
                tripCount: c,
                distanceKm: dists[slot] ?? 0.0,
                ratio: trips.isEmpty ? 0.0 : Double(c) / Double(total)
            )
        }
    }

    private static func buildEnergyCostSummary(
        trips: [RecordedTrip],
        summary: RidePeriodSummary,
        pricePerKwh: Double,
        chargingEfficiency: Double,
        enabled: Bool
    ) -> RidePeriodicEnergyCostSummary {
        let eff = min(1.0, max(0.1, chargingEfficiency.isFinite ? chargingEfficiency : 0.88))
        let price = max(0.0, pricePerKwh.isFinite ? pricePerKwh : 1.60)

        let regenRatio: Double? = summary.totalConsumedWh > 0.01
            ? (summary.totalRegenWh / summary.totalConsumedWh) * 100.0
            : nil
        let regenEqKm: Double? = {
            guard let whPerKm = summary.avgWhPerKm, whPerKm > 1.0, summary.totalRegenWh > 0.01 else { return nil }
            return summary.totalRegenWh / whPerKm
        }()

        // REPORT-03: Align electricity cost calculation 1:1 with `RideHistoryAnalyzer.summarize`
        // (accumulate net Wh strictly across energy-valid trips where dist >= 0.1 and (cons > 0.01 || reg > 0.01)).
        var energyValidDist = 0.0
        var energyValidNetWh = 0.0
        for t in trips {
            let s = t.summary
            let dist = max(0.0, s.distanceKm.isFinite ? s.distanceKm : 0.0)
            let cons = max(0.0, s.consumedWh.isFinite ? s.consumedWh : 0.0)
            let reg = max(0.0, s.regenWh.isFinite ? s.regenWh : 0.0)
            if dist >= 0.1, (cons > 0.01 || reg > 0.01) {
                energyValidDist += dist
                energyValidNetWh += (cons - reg)
            }
        }

        let batteryCost: Double?
        let gridCost: Double?
        if enabled, energyValidDist > 0.0 {
            let netKwh = max(0.0, energyValidNetWh) / 1000.0
            batteryCost = netKwh * price
            gridCost = (netKwh / eff) * price
        } else {
            batteryCost = nil
            gridCost = nil
        }

        return RidePeriodicEnergyCostSummary(
            totalConsumedWh: summary.totalConsumedWh,
            totalRegenWh: summary.totalRegenWh,
            totalNetWh: summary.totalNetWh,
            avgWhPerKm: summary.avgWhPerKm,
            regenRatioPercent: regenRatio,
            regenEquivalentKm: regenEqKm,
            batterySideCostYuan: batteryCost,
            gridSideCostYuan: gridCost,
            electricityPricePerKwh: price,
            chargingEfficiency: eff
        )
    }

    private static func buildCompleteTrendBuckets(
        trips: [RecordedTrip],
        periodKey: RideReportPeriodKey,
        interval: DateInterval,
        calendar: Calendar
    ) -> [RideTrendBucket] {
        func summarizeBucket(_ list: [RecordedTrip]) -> (dist: Double, dur: Double, avgWh: Double?) {
            var dist = 0.0, dur = 0.0, validDist = 0.0, validNet = 0.0
            for t in list {
                let s = t.summary
                let d = (s.distanceKm.isFinite && s.distanceKm > 0) ? s.distanceKm : 0.0
                let du = (s.durationSec.isFinite && s.durationSec > 0) ? s.durationSec : 0.0
                let cons = (s.consumedWh.isFinite && s.consumedWh > 0) ? s.consumedWh : 0.0
                let reg = (s.regenWh.isFinite && s.regenWh > 0) ? s.regenWh : 0.0
                dist += d; dur += du
                if d >= 0.1 && (cons > 0.01 || reg > 0.01) {
                    validDist += d
                    validNet += (cons - reg)
                }
            }
            let wh = (validDist >= 0.1 && validNet > 0.01) ? (validNet / validDist) : nil
            return (dist, dur, wh)
        }

        switch periodKey.kind {
        case .week:
            // Fixed 7 buckets: Mon..Sun
            let weekdayLabels = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
            var buckets: [RideTrendBucket] = []
            for dayOffset in 0..<7 {
                guard let dayStart = calendar.date(byAdding: .day, value: dayOffset, to: interval.start),
                      let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { continue }
                let lo = dayStart.timeIntervalSince1970
                let hi = dayEnd.timeIntervalSince1970
                let dayTrips = trips.filter { $0.summary.startedAt >= lo && $0.summary.startedAt < hi }
                let agg = summarizeBucket(dayTrips)
                buckets.append(RideTrendBucket(
                    id: "\(periodKey.id)-D\(dayOffset + 1)",
                    label: weekdayLabels[dayOffset],
                    startTimestamp: lo,
                    tripCount: dayTrips.count,
                    distanceKm: agg.dist,
                    durationSec: agg.dur,
                    avgWhPerKm: agg.avgWh
                ))
            }
            return buckets

        case .month:
            // Active day buckets in chronological order (matching compact display)
            let totalDays = max(1, calendar.dateComponents([.day], from: interval.start, to: interval.end).day ?? 30)
            var buckets: [RideTrendBucket] = []
            for dayOffset in 0..<totalDays {
                guard let dayStart = calendar.date(byAdding: .day, value: dayOffset, to: interval.start),
                      let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { continue }
                let lo = dayStart.timeIntervalSince1970
                let hi = dayEnd.timeIntervalSince1970
                let dayTrips = trips.filter { $0.summary.startedAt >= lo && $0.summary.startedAt < hi }
                let agg = summarizeBucket(dayTrips)
                buckets.append(RideTrendBucket(
                    id: "\(periodKey.id)-\(String(format: "%02d", dayOffset + 1))",
                    label: "\(dayOffset + 1)日",
                    startTimestamp: lo,
                    tripCount: dayTrips.count,
                    distanceKm: agg.dist,
                    durationSec: agg.dur,
                    avgWhPerKm: agg.avgWh
                ))
            }
            return buckets

        case .year:
            // Fixed 12 buckets: 1月..12月
            var buckets: [RideTrendBucket] = []
            for m in 1...12 {
                var comps = DateComponents()
                comps.year = periodKey.year
                comps.month = m
                comps.day = 1
                guard let mStart = calendar.date(from: comps),
                      let mEnd = calendar.date(byAdding: .month, value: 1, to: mStart) else { continue }
                let lo = mStart.timeIntervalSince1970
                let hi = mEnd.timeIntervalSince1970
                let monthTrips = trips.filter { $0.summary.startedAt >= lo && $0.summary.startedAt < hi }
                let agg = summarizeBucket(monthTrips)
                buckets.append(RideTrendBucket(
                    id: String(format: "%04d-%02d", periodKey.year, m),
                    label: "\(m)月",
                    startTimestamp: lo,
                    tripCount: monthTrips.count,
                    distanceKm: agg.dist,
                    durationSec: agg.dur,
                    avgWhPerKm: agg.avgWh
                ))
            }
            return buckets
        }
    }

    private static func buildBatteryUsage(
        trips: [RecordedTrip],
        metadataByTripId: [String: RideTripSidecarMetadata],
        selectedBatteryLabel: String?
    ) -> RidePeriodicBatteryUsageSummary {
        // Reuse RideProAnalyzer for strict battery-isolated cycle & alert calculation
        let longTerm = RideProAnalyzer.analyzeBatteryLongTermHealth(
            trips: trips,
            metadataByTripId: metadataByTripId,
            selectedBatteryLabel: selectedBatteryLabel
        )

        struct GroupAcc {
            let id: String
            var label: String
            var uuid: String?
            var isUnbound: Bool
            var tripCount: Int = 0
            var distanceKm: Double = 0.0
            var dischargedWh: Double = 0.0
            var maxDelta: Int? = nil
            var maxCellTemp: Double? = nil
            var maxMosTemp: Double? = nil
        }

        var groups: [String: GroupAcc] = [:]
        var overallMaxDelta: Int?
        var overallMaxCellTemp: Double?
        var overallMaxMosTemp: Double?
        var totalDistance = 0.0

        for trip in trips {
            let s = trip.summary
            let meta = metadataByTripId[trip.id]
            let dist = (s.distanceKm.isFinite && s.distanceKm > 0) ? s.distanceKm : 0.0
            let discharged = (s.consumedWh.isFinite && s.consumedWh > 0) ? s.consumedWh : 0.0
            totalDistance += dist

            if let d = s.maxCellDeltaMv { overallMaxDelta = max(overallMaxDelta ?? d, d) }
            if let ct = s.maxCellTempC, ct.isFinite { overallMaxCellTemp = max(overallMaxCellTemp ?? ct, ct) }
            if let mt = s.maxMosTempC, mt.isFinite { overallMaxMosTemp = max(overallMaxMosTemp ?? mt, mt) }

            let normUUID = RideBatterySnapshotResolver.normalizedUUID(meta?.batteryDeviceUUID)
            let normLabel = RideBatterySnapshotResolver.normalizedLabel(meta?.batterySnapshotLabel)
            let key: String
            let displayLabel: String
            let isUnbound: Bool
            if let uuid = normUUID {
                key = "uuid:\(uuid)"
                displayLabel = normLabel ?? "电池 · \(uuid.prefix(8))"
                isUnbound = false
            } else if let lbl = normLabel {
                key = "label:\(lbl)"
                displayLabel = lbl
                isUnbound = false
            } else {
                key = "unbound"
                displayLabel = "未绑定电池记录"
                isUnbound = true
            }

            var acc = groups[key] ?? GroupAcc(id: key, label: displayLabel, uuid: normUUID, isUnbound: isUnbound)
            acc.tripCount += 1
            acc.distanceKm += dist
            acc.dischargedWh += discharged
            if let d = s.maxCellDeltaMv { acc.maxDelta = max(acc.maxDelta ?? d, d) }
            if let ct = s.maxCellTempC, ct.isFinite { acc.maxCellTemp = max(acc.maxCellTemp ?? ct, ct) }
            if let mt = s.maxMosTempC, mt.isFinite { acc.maxMosTemp = max(acc.maxMosTemp ?? mt, mt) }
            groups[key] = acc
        }

        let entries = groups.values
            .sorted { $0.distanceKm > $1.distanceKm }
            .map { acc in
                RideBatteryUsageEntry(
                    id: acc.id,
                    label: acc.label,
                    deviceUUID: acc.uuid,
                    isUnbound: acc.isUnbound,
                    tripCount: acc.tripCount,
                    distanceKm: acc.distanceKm,
                    distanceShareRatio: totalDistance > 0.0 ? (acc.distanceKm / totalDistance) : 0.0,
                    dischargedWh: acc.dischargedWh,
                    maxCellDeltaMv: acc.maxDelta,
                    maxCellTempC: acc.maxCellTemp,
                    maxMosTempC: acc.maxMosTemp
                )
            }

        return RidePeriodicBatteryUsageSummary(
            batteries: entries,
            maxCellDeltaMv: overallMaxDelta,
            maxCellTempC: overallMaxCellTemp,
            maxMosTempC: overallMaxMosTemp,
            weakCellAlertCount: longTerm.weakCellAlertCount,
            cellDeltaSpikeCount: longTerm.cellDeltaSpikeCount,
            highTempAlertCount: longTerm.highTempAlertCount,
            equivalentFullCycles: longTerm.equivalentFullCycles,
            cycleNote: longTerm.note
        )
    }

    private static func buildPersonalRecords(
        periodTrips: [RecordedTrip],
        allTrips: [RecordedTrip],
        calendarDays: [RideCalendarDayBucket],
        calendar: Calendar
    ) -> [RidePeriodicPersonalRecord] {
        guard !periodTrips.isEmpty else { return [] }

        func tripEff(_ t: RecordedTrip) -> Double? {
            let s = t.summary
            guard s.distanceKm >= minDistanceForBestEfficiencyPRKm else { return nil }
            if let avg = s.avgWhPerKm, avg.isFinite, avg >= 10.0, avg <= 150.0 { return avg }
            let net = s.consumedWh - max(0.0, s.regenWh)
            guard net > 0.01 else { return nil }
            let rate = net / s.distanceKm
            return (rate >= 10.0 && rate <= 150.0) ? rate : nil
        }

        // REPORT-04: Historical PR baseline MUST strictly use trips/days occurring BEFORE the record timestamp.
        // Strictly exceeding the prior best counts as NEW PR; ties do NOT count; future rides never erase historical PRs.
        func priorTrips(before ts: TimeInterval, excludingId: String?) -> [RecordedTrip] {
            allTrips.filter { t in
                t.summary.startedAt < ts && (excludingId == nil || t.id != excludingId)
            }
        }

        // Group all historical trips by local calendar day start timestamp for daily distance PR comparison
        var allDayDistByStartTs: [TimeInterval: Double] = [:]
        for t in allTrips {
            let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: t.summary.startedAt)).timeIntervalSince1970
            let d = (t.summary.distanceKm.isFinite && t.summary.distanceKm > 0) ? t.summary.distanceKm : 0.0
            allDayDistByStartTs[dayStart, default: 0.0] += d
        }

        var records: [RidePeriodicPersonalRecord] = []

        if let longest = periodTrips.max(by: {
            if abs($0.summary.distanceKm - $1.summary.distanceKm) > 1e-6 {
                return $0.summary.distanceKm < $1.summary.distanceKm
            }
            return $0.summary.startedAt > $1.summary.startedAt
        }), longest.summary.distanceKm > 0 {
            let priorMax = priorTrips(before: longest.summary.startedAt, excludingId: longest.id)
                .map(\.summary.distanceKm)
                .filter { $0.isFinite && $0 > 0 }
                .max()
            let isPR = priorMax.map { longest.summary.distanceKm > $0 + 1e-6 } ?? false
            records.append(RidePeriodicPersonalRecord(
                id: "longest_distance",
                title: "最长单次里程",
                valueText: String(format: "%.2f km", longest.summary.distanceKm),
                numericValue: longest.summary.distanceKm,
                unit: "km",
                tripId: longest.id,
                achievedAt: longest.summary.startedAt,
                isAllTimePR: isPR
            ))
        }

        if let bestDay = calendarDays.max(by: {
            if abs($0.distanceKm - $1.distanceKm) > 1e-6 {
                return $0.distanceKm < $1.distanceKm
            }
            return $0.dayStartTimestamp > $1.dayStartTimestamp
        }), bestDay.distanceKm > 0 {
            let priorDayMax = allDayDistByStartTs
                .filter { $0.key < bestDay.dayStartTimestamp && $0.value > 0 }
                .values
                .max()
            let isPR = priorDayMax.map { bestDay.distanceKm > $0 + 1e-6 } ?? false
            records.append(RidePeriodicPersonalRecord(
                id: "longest_day_distance",
                title: "单日最远里程",
                valueText: String(format: "%.2f km", bestDay.distanceKm),
                numericValue: bestDay.distanceKm,
                unit: "km",
                tripId: nil,
                achievedAt: bestDay.dayStartTimestamp,
                isAllTimePR: isPR
            ))
        }

        if let fastest = periodTrips.max(by: {
            if abs($0.summary.maxSpeedKmh - $1.summary.maxSpeedKmh) > 1e-6 {
                return $0.summary.maxSpeedKmh < $1.summary.maxSpeedKmh
            }
            return $0.summary.startedAt > $1.summary.startedAt
        }), fastest.summary.maxSpeedKmh > 0 {
            let priorMax = priorTrips(before: fastest.summary.startedAt, excludingId: fastest.id)
                .map(\.summary.maxSpeedKmh)
                .filter { $0.isFinite && $0 > 0 }
                .max()
            let isPR = priorMax.map { fastest.summary.maxSpeedKmh > $0 + 1e-6 } ?? false
            records.append(RidePeriodicPersonalRecord(
                id: "highest_speed",
                title: "最高车速",
                valueText: String(format: "%.1f km/h", fastest.summary.maxSpeedKmh),
                numericValue: fastest.summary.maxSpeedKmh,
                unit: "km/h",
                tripId: fastest.id,
                achievedAt: fastest.summary.startedAt,
                isAllTimePR: isPR
            ))
        }

        if let peakP = periodTrips.max(by: {
            if abs($0.summary.peakPowerWatts - $1.summary.peakPowerWatts) > 1e-6 {
                return $0.summary.peakPowerWatts < $1.summary.peakPowerWatts
            }
            return $0.summary.startedAt > $1.summary.startedAt
        }), peakP.summary.peakPowerWatts > 0 {
            let priorMax = priorTrips(before: peakP.summary.startedAt, excludingId: peakP.id)
                .map(\.summary.peakPowerWatts)
                .filter { $0.isFinite && $0 > 0 }
                .max()
            let isPR = priorMax.map { peakP.summary.peakPowerWatts > $0 + 1e-6 } ?? false
            records.append(RidePeriodicPersonalRecord(
                id: "highest_power",
                title: "最高输出功率",
                valueText: "\(Int(peakP.summary.peakPowerWatts.rounded())) W",
                numericValue: peakP.summary.peakPowerWatts,
                unit: "W",
                tripId: peakP.id,
                achievedAt: peakP.summary.startedAt,
                isAllTimePR: isPR
            ))
        }

        let effCandidates = periodTrips.compactMap { t -> (RecordedTrip, Double)? in
            guard let eff = tripEff(t) else { return nil }
            return (t, eff)
        }
        if let bestEff = effCandidates.min(by: {
            if abs($0.1 - $1.1) > 1e-6 { return $0.1 < $1.1 }
            return $0.0.summary.startedAt < $1.0.summary.startedAt
        }) {
            let priorBestEff = priorTrips(before: bestEff.0.summary.startedAt, excludingId: bestEff.0.id)
                .compactMap(tripEff)
                .min()
            let isPR = priorBestEff.map { bestEff.1 < $0 - 1e-6 } ?? false
            records.append(RidePeriodicPersonalRecord(
                id: "lowest_efficiency",
                title: "最低单趟能耗 (≥3km)",
                valueText: String(format: "%.1f Wh/km", bestEff.1),
                numericValue: bestEff.1,
                unit: "Wh/km",
                tripId: bestEff.0.id,
                achievedAt: bestEff.0.summary.startedAt,
                isAllTimePR: isPR
            ))
        }

        return records
    }

    public static func buildFootprint(
        trips: [RecordedTrip],
        maskStartEnd: Bool
    ) -> RidePeriodicFootprintSummary {
        buildFootprint(
            trips: trips,
            privacyPolicy: PrivacyMaskingPolicy(
                maskStartEndRegion: maskStartEnd,
                startEndRadiusMeters: 300.0,
                customZones: []
            )
        )
    }

    public static func buildFootprint(
        trips: [RecordedTrip],
        privacyPolicy: PrivacyMaskingPolicy
    ) -> RidePeriodicFootprintSummary {
        // Select up to `maxFootprintTracks` trips with valid GPS, prioritizing longer rides
        let gpsCandidates = trips
            .filter { $0.trackPoints.count >= 2 }
            .sorted {
                if abs($0.summary.distanceKm - $1.summary.distanceKm) > 0.1 {
                    return $0.summary.distanceKm > $1.summary.distanceKm
                }
                return $0.summary.startedAt > $1.summary.startedAt
            }
            .prefix(maxFootprintTracks)

        var tracks: [RidePeriodicFootprintTrack] = []
        var hiddenByPrivacy = 0
        var minLat = Double.greatestFiniteMagnitude
        var maxLat = -Double.greatestFiniteMagnitude
        var minLon = Double.greatestFiniteMagnitude
        var maxLon = -Double.greatestFiniteMagnitude

        for trip in gpsCandidates {
            let rawValid = trip.trackPoints.filter {
                TripGeoMath.isValidCoordinate(latitude: $0.latitude, longitude: $0.longitude)
            }
            guard rawValid.count >= 2 else { continue }

            let maskedResult = RideSharePrivacyHelper.maskedTrackSegments(
                from: trip.trackPoints,
                policy: privacyPolicy
            )
            let maskedSegments = maskedResult.coordinateSegments
            guard !maskedSegments.isEmpty else {
                if privacyPolicy.isMaskingActive { hiddenByPrivacy += 1 }
                continue
            }

            // REPORT-07 / REPORT-08 + Custom Privacy Zones: Downsample each disconnected visible segment
            // independently while enforcing every active start/end & custom privacy circle on every emitted chord.
            var privacyCircles: [(center: (Double, Double), radiusMeters: Double)] = []
            if privacyPolicy.maskStartEndRegion && privacyPolicy.startEndRadiusMeters > 0.0 {
                privacyCircles.append(((rawValid.first!.latitude, rawValid.first!.longitude), privacyPolicy.startEndRadiusMeters))
                privacyCircles.append(((rawValid.last!.latitude, rawValid.last!.longitude), privacyPolicy.startEndRadiusMeters))
            }
            for zone in privacyPolicy.enabledCustomZones {
                privacyCircles.append(((zone.centerLatitudeWGS84, zone.centerLongitudeWGS84), zone.radiusMeters))
            }
            let totalRawPoints = maskedSegments.reduce(0) { $0 + $1.count }
            var remainingBudget = maxPointsPerFootprintTrack
            var sampledSegments: [[RideFootprintCoord]] = []
            sampledSegments.reserveCapacity(maskedSegments.count)
            for (segIndex, seg) in maskedSegments.enumerated() {
                guard remainingBudget >= 2 else { break }
                let segmentsRemaining = maskedSegments.count - segIndex
                let maxForThisSegment = max(2, remainingBudget - max(0, (segmentsRemaining - 1) * 2))
                let proportionalBudget: Int
                if totalRawPoints <= maxPointsPerFootprintTrack {
                    proportionalBudget = min(seg.count, maxForThisSegment)
                } else {
                    let share = Double(seg.count) / Double(max(1, totalRawPoints))
                    proportionalBudget = min(
                        maxForThisSegment,
                        max(2, Int((share * Double(maxPointsPerFootprintTrack)).rounded()))
                    )
                }
                let safePieces = downsamplePrivacySafeSegment(
                    seg,
                    maxPoints: proportionalBudget,
                    privacyCircles: privacyCircles
                )
                for piece in safePieces where piece.count >= 2 {
                    for pt in piece {
                        minLat = min(minLat, pt.latitude)
                        maxLat = max(maxLat, pt.latitude)
                        minLon = min(minLon, pt.longitude)
                        maxLon = max(maxLon, pt.longitude)
                    }
                    sampledSegments.append(piece)
                    remainingBudget = max(0, remainingBudget - piece.count)
                }
            }
            guard !sampledSegments.isEmpty else {
                if privacyPolicy.isMaskingActive { hiddenByPrivacy += 1 }
                continue
            }
            tracks.append(RidePeriodicFootprintTrack(tripId: trip.id, segments: sampledSegments))
        }

        return RidePeriodicFootprintSummary(
            tracks: tracks,
            includedTripCount: tracks.count,
            privacyMaskedHiddenCount: hiddenByPrivacy,
            minLatitude: tracks.isEmpty ? nil : minLat,
            maxLatitude: tracks.isEmpty ? nil : maxLat,
            minLongitude: tracks.isEmpty ? nil : minLon,
            maxLongitude: tracks.isEmpty ? nil : maxLon
        )
    }

    /// Downsamples a visible polyline segment within `maxPoints` while guaranteeing that no
    /// emitted chord `(a, b)` enters any 300m privacy circle (REPORT-08).
    /// - First reserves a small refinement headroom when downsampling under privacy masking so
    ///   chords hugging a 300m boundary can be subdivided using intermediate original points.
    /// - If a chord still violates a privacy circle once budget is exhausted, splits the segment
    ///   across that chord (dropping `< 2`-point fragments) so no shortcut ever crosses the circle.
    private static func downsamplePrivacySafeSegment(
        _ coords: [(Double, Double)],
        maxPoints: Int,
        privacyCircles: [(center: (Double, Double), radiusMeters: Double)]
    ) -> [[RideFootprintCoord]] {
        guard coords.count >= 2, maxPoints >= 2 else { return [] }

        var indices: [Int]
        if coords.count <= maxPoints {
            indices = Array(0..<coords.count)
        } else {
            let reserve = (!privacyCircles.isEmpty && maxPoints >= 10) ? min(10, maxPoints / 5) : 0
            let initialCount = max(2, maxPoints - reserve)
            indices = []
            indices.reserveCapacity(maxPoints)
            let lastIdx = Double(coords.count - 1)
            let denom = Double(initialCount - 1)
            for i in 0..<initialCount {
                let idx = min(coords.count - 1, Int((Double(i) / denom * lastIdx).rounded()))
                if indices.last != idx {
                    indices.append(idx)
                }
            }
            if indices.last != coords.count - 1 {
                indices.append(coords.count - 1)
            }
        }

        guard !privacyCircles.isEmpty else {
            let mapped = indices.map { RideFootprintCoord(latitude: coords[$0].0, longitude: coords[$0].1) }
            return mapped.count >= 2 ? [mapped] : []
        }

        func chordViolatesPrivacy(_ aIdx: Int, _ bIdx: Int) -> Bool {
            let a = coords[aIdx]
            let b = coords[bIdx]
            for circle in privacyCircles {
                if RideSharePrivacyHelper.segmentViolatesPrivacyCircle(
                    segStart: a,
                    segEnd: b,
                    center: circle.center,
                    maskRadiusMeters: circle.radiusMeters
                ) {
                    return true
                }
            }
            return false
        }

        // Refine violating chords by inserting midpoint original indices while budget permits.
        var cursor = 0
        while cursor + 1 < indices.count && indices.count < maxPoints {
            let aIdx = indices[cursor]
            let bIdx = indices[cursor + 1]
            if chordViolatesPrivacy(aIdx, bIdx), bIdx - aIdx > 1 {
                let mid = (aIdx + bIdx) / 2
                indices.insert(mid, at: cursor + 1)
            } else {
                cursor += 1
            }
        }

        // Final invariant enforcement: split across any remaining chord that still enters a 300m circle.
        var pieces: [[RideFootprintCoord]] = []
        var current: [RideFootprintCoord] = [RideFootprintCoord(latitude: coords[indices[0]].0, longitude: coords[indices[0]].1)]
        for i in 1..<indices.count {
            let prevIdx = indices[i - 1]
            let nextIdx = indices[i]
            let nextCoord = RideFootprintCoord(latitude: coords[nextIdx].0, longitude: coords[nextIdx].1)
            if chordViolatesPrivacy(prevIdx, nextIdx) {
                if current.count >= 2 {
                    pieces.append(current)
                }
                current = [nextCoord]
            } else {
                current.append(nextCoord)
            }
        }
        if current.count >= 2 {
            pieces.append(current)
        }
        return pieces
    }

    private static func segmentMinDistanceMeters(
        from a: (Double, Double),
        to b: (Double, Double),
        toPoint c: (Double, Double)
    ) -> Double {
        RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: c, segStart: a, segEnd: b)
    }
}
