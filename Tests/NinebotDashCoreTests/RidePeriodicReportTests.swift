// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class RidePeriodicReportTests: XCTestCase {

    private struct VectorTrip: Decodable {
        let id: String
        let startedAt: Double
        let distanceKm: Double
        let durationSec: Double
        let maxSpeedKmh: Double
        let peakPowerWatts: Double
        let consumedWh: Double
        let regenWh: Double
        let maxCellDeltaMv: Int?
        let maxCellTempC: Double?
        let maxMosTempC: Double?
        let batteryUUID: String?
        let batteryLabel: String?
        let batteryNominalWh: Double?
    }

    private struct ExpectedMonthly: Decodable {
        let periodId: String
        let tripCount: Int
        let activeRidingDays: Int
        let longestStreakDays: Int
        let totalDistanceKm: Double
        let totalDurationSec: Double
        let totalConsumedWh: Double
        let totalRegenWh: Double
        let totalNetWh: Double
        let avgWhPerKm: Double
        let regenRatioPercent: Double
        let regenEquivalentKm: Double
        let batterySideCostYuan: Double
        let gridSideCostYuan: Double
        let distanceDeltaRatio: Double
        let activeDaysDeltaRatio: Double
        let avgWhPerKmDeltaRatio: Double
        let regenWhDeltaRatio: Double
        let maxCellDeltaMv: Int
        let weakCellAlertCount: Int
        let cellDeltaSpikeCount: Int
        let equivalentFullCycles: Double
    }

    private struct VectorFile: Decodable {
        let schemaVersion: Int
        let feature: String
        let tolerance: Double
        let timeZoneSecondsFromGMT: Int
        let electricityPricePerKwh: Double
        let chargingEfficiency: Double
        let referenceTimestamp: Double
        let trips: [VectorTrip]
        let expectedDec2026Monthly: ExpectedMonthly
    }

    private func loadVectors() throws -> VectorFile {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repoRoot
            .appendingPathComponent("Custom")
            .appendingPathComponent("test_vectors")
            .appendingPathComponent("periodic_ride_report_vectors.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VectorFile.self, from: data)
    }

    func testGoldenMonthlyReportVectors() throws {
        let vf = try loadVectors()
        let tol = vf.tolerance
        let tz = TimeZone(secondsFromGMT: vf.timeZoneSecondsFromGMT)!

        var trips: [RecordedTrip] = []
        var meta: [String: RideTripSidecarMetadata] = [:]
        for vt in vf.trips {
            let net = vt.consumedWh - vt.regenWh
            let summary = CustomTripArchiveSummary(
                id: vt.id,
                startedAt: vt.startedAt,
                endedAt: vt.startedAt + vt.durationSec,
                distanceKm: vt.distanceKm,
                durationSec: vt.durationSec,
                maxSpeedKmh: vt.maxSpeedKmh,
                avgSpeedKmh: vt.distanceKm / (vt.durationSec / 3600.0),
                peakPowerWatts: vt.peakPowerWatts,
                peakRegenWatts: 400.0,
                consumedWh: vt.consumedWh,
                regenWh: vt.regenWh,
                avgWhPerKm: net / vt.distanceKm,
                maxCellDeltaMv: vt.maxCellDeltaMv,
                maxCellTempC: vt.maxCellTempC,
                maxMosTempC: vt.maxMosTempC,
                archiveReason: "manual"
            )
            trips.append(RecordedTrip(summary: summary, trackPoints: []))
            meta[vt.id] = RideTripSidecarMetadata(
                batteryDeviceUUID: vt.batteryUUID,
                batterySnapshotLabel: vt.batteryLabel,
                batteryNominalWh: vt.batteryNominalWh
            )
        }

        let key = RideReportPeriodKey(kind: .month, year: 2026, ordinal: 12)
        let report = RidePeriodicReportEngine.generateReport(
            trips: trips,
            periodKey: key,
            metadataByTripId: meta,
            electricityPricePerKwh: vf.electricityPricePerKwh,
            chargingEfficiency: vf.chargingEfficiency,
            referenceDate: Date(timeIntervalSince1970: vf.referenceTimestamp),
            timeZone: tz
        )

        let exp = vf.expectedDec2026Monthly
        XCTAssertEqual(report.periodKey.id, exp.periodId)
        XCTAssertEqual(report.summary.tripCount, exp.tripCount)
        XCTAssertEqual(report.activeRidingDays, exp.activeRidingDays)
        XCTAssertEqual(report.longestStreakDays, exp.longestStreakDays)
        XCTAssertEqual(report.summary.totalDistanceKm, exp.totalDistanceKm, accuracy: tol)
        XCTAssertEqual(report.summary.totalDurationSec, exp.totalDurationSec, accuracy: tol)
        XCTAssertEqual(report.energyAndCost.totalConsumedWh, exp.totalConsumedWh, accuracy: tol)
        XCTAssertEqual(report.energyAndCost.totalRegenWh, exp.totalRegenWh, accuracy: tol)
        XCTAssertEqual(report.energyAndCost.totalNetWh, exp.totalNetWh, accuracy: tol)
        XCTAssertEqual(report.energyAndCost.avgWhPerKm ?? -1, exp.avgWhPerKm, accuracy: tol)
        XCTAssertEqual(report.energyAndCost.regenRatioPercent ?? -1, exp.regenRatioPercent, accuracy: tol)
        XCTAssertEqual(report.energyAndCost.regenEquivalentKm ?? -1, exp.regenEquivalentKm, accuracy: tol)
        XCTAssertEqual(report.energyAndCost.batterySideCostYuan ?? -1, exp.batterySideCostYuan, accuracy: tol)
        XCTAssertEqual(report.energyAndCost.gridSideCostYuan ?? -1, exp.gridSideCostYuan, accuracy: tol)
        XCTAssertEqual(report.comparison?.distanceDeltaRatio ?? -99, exp.distanceDeltaRatio, accuracy: tol)
        XCTAssertEqual(report.comparison?.activeDaysDeltaRatio ?? -99, exp.activeDaysDeltaRatio, accuracy: tol)
        XCTAssertEqual(report.comparison?.avgWhPerKmDeltaRatio ?? -99, exp.avgWhPerKmDeltaRatio, accuracy: tol)
        XCTAssertEqual(report.comparison?.regenWhDeltaRatio ?? -99, exp.regenWhDeltaRatio, accuracy: tol)
        XCTAssertEqual(report.batteryUsage.maxCellDeltaMv, exp.maxCellDeltaMv)
        XCTAssertEqual(report.batteryUsage.weakCellAlertCount, exp.weakCellAlertCount)
        XCTAssertEqual(report.batteryUsage.cellDeltaSpikeCount, exp.cellDeltaSpikeCount)
        XCTAssertEqual(report.batteryUsage.equivalentFullCycles ?? -1, exp.equivalentFullCycles, accuracy: tol)
        XCTAssertEqual(report.trends.count, 31)
    }

    func testISOWeekYearBoundaryAndAvailablePeriodsIndex() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        // 2026-12-28 is Monday of ISO week 2026-W53
        let dec28 = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 9))!
        let weekKey = RideReportPeriodKey.from(date: dec28, kind: .week, timeZone: tz)
        XCTAssertEqual(weekKey.year, 2026)
        XCTAssertEqual(weekKey.ordinal, 53)
        XCTAssertEqual(weekKey.nextKey(timeZone: tz), RideReportPeriodKey(kind: .week, year: 2027, ordinal: 1))

        let t1 = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "w-1", startedAt: dec28.timeIntervalSince1970, endedAt: dec28.timeIntervalSince1970 + 600,
                distanceKm: 6.5, durationSec: 600, maxSpeedKmh: 40, avgSpeedKmh: 39,
                peakPowerWatts: 1800, peakRegenWatts: 200, consumedWh: 200, regenWh: 20,
                avgWhPerKm: 27.7, maxCellDeltaMv: 18, maxCellTempC: 28, maxMosTempC: 35,
                archiveReason: "manual"
            ),
            trackPoints: []
        )

        let weekIndex = RidePeriodicReportEngine.availablePeriods(
            trips: [t1], kind: .week, referenceDate: dec28, timeZone: tz
        )
        XCTAssertEqual(weekIndex.count, 1)
        XCTAssertEqual(weekIndex[0].periodKey, weekKey)
        XCTAssertTrue(weekIndex[0].isCurrentPeriod)
        XCTAssertEqual(weekIndex[0].activeDays, 1)

        let weekReport = RidePeriodicReportEngine.generateReport(
            trips: [t1], periodKey: weekKey, referenceDate: dec28, timeZone: tz
        )
        XCTAssertEqual(weekReport.trends.count, 7)
        XCTAssertEqual(weekReport.trends[0].label, "周一")
        XCTAssertEqual(weekReport.trends[0].distanceKm, 6.5, accuracy: 1e-4)
        XCTAssertEqual(weekReport.trends[6].label, "周日")
        XCTAssertNil(weekReport.comparison?.distanceDeltaRatio) // Previous week had 0 km -> nil, never Inf
    }

    func testMultiBatteryIsolationAndFootprintPrivacyMasking() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let jan10 = cal.date(from: DateComponents(year: 2026, month: 1, day: 10, hour: 8))!

        // Build a 1.5 km straight track (so 300m start/end masking leaves middle points)
        let longTrack: [TripTrackPoint] = (0...15).map { i in
            TripTrackPoint(
                timestamp: jan10.timeIntervalSince1970 + Double(i * 10),
                latitude: 31.2300 + Double(i) * 0.001,
                longitude: 121.4700,
                speedKmh: 30
            )
        }
        // Build a 150m short track (should be completely hidden by 300m start/end mask)
        let shortTrack: [TripTrackPoint] = (0...5).map { i in
            TripTrackPoint(
                timestamp: jan10.timeIntervalSince1970 + 3600 + Double(i * 5),
                latitude: 31.2400 + Double(i) * 0.0002,
                longitude: 121.4800,
                speedKmh: 20
            )
        }

        let tLong = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "t-long", startedAt: jan10.timeIntervalSince1970, endedAt: jan10.timeIntervalSince1970 + 150,
                distanceKm: 4.0, durationSec: 150, maxSpeedKmh: 45, avgSpeedKmh: 30,
                peakPowerWatts: 2000, peakRegenWatts: 100, consumedWh: 120, regenWh: 10,
                avgWhPerKm: 27.5, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 38,
                archiveReason: "manual"
            ),
            trackPoints: longTrack
        )
        let tShort = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "t-short", startedAt: jan10.timeIntervalSince1970 + 3600, endedAt: jan10.timeIntervalSince1970 + 3625,
                distanceKm: 0.5, durationSec: 25, maxSpeedKmh: 22, avgSpeedKmh: 18,
                peakPowerWatts: 800, peakRegenWatts: 0, consumedWh: 20, regenWh: 0,
                avgWhPerKm: 40.0, maxCellDeltaMv: 15, maxCellTempC: 25, maxMosTempC: 30,
                archiveReason: "manual"
            ),
            trackPoints: shortTrack
        )

        let meta: [String: RideTripSidecarMetadata] = [
            "t-long": RideTripSidecarMetadata(
                batteryDeviceUUID: "11111111-2222-3333-4444-555555555555",
                batterySnapshotLabel: "72V 50Ah",
                batteryNominalWh: 3600
            ),
            "t-short": RideTripSidecarMetadata(
                batteryDeviceUUID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                batterySnapshotLabel: "60V 30Ah",
                batteryNominalWh: 1800
            )
        ]

        let yearReport = RidePeriodicReportEngine.generateReport(
            trips: [tLong, tShort],
            periodKey: RideReportPeriodKey(kind: .year, year: 2026, ordinal: 1),
            metadataByTripId: meta,
            includeFootprint: true,
            maskFootprintStartEnd: true,
            referenceDate: jan10,
            timeZone: tz
        )

        XCTAssertEqual(yearReport.trends.count, 12)
        // Two distinct batteries -> cycles must be nil to prevent mixed calculation
        XCTAssertEqual(yearReport.batteryUsage.batteries.count, 2)
        XCTAssertNil(yearReport.batteryUsage.equivalentFullCycles)
        // Footprint masking keeps long track and hides short track
        XCTAssertEqual(yearReport.footprint.includedTripCount, 1)
        XCTAssertEqual(yearReport.footprint.privacyMaskedHiddenCount, 1)
        XCTAssertNotNil(yearReport.footprint.minLatitude)
    }

    // MARK: - REPORT-01 / REPORT-03 / REPORT-04 Regression Tests

    func testREPORT01_FootprintSnapshotStrictlyRespectsMatchedTripsFilter() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 5, day: 10, hour: 9))!

        func makeGpsTrip(id: String, latBase: Double) -> RecordedTrip {
            let pts = (0...15).map { i in
                TripTrackPoint(timestamp: day.timeIntervalSince1970 + Double(i * 10), latitude: latBase + Double(i) * 0.001, longitude: 121.47, speedKmh: 30)
            }
            return RecordedTrip(
                summary: CustomTripArchiveSummary(
                    id: id, startedAt: day.timeIntervalSince1970, endedAt: day.timeIntervalSince1970 + 150,
                    distanceKm: 5.0, durationSec: 150, maxSpeedKmh: 40, avgSpeedKmh: 30,
                    peakPowerWatts: 1800, peakRegenWatts: 100, consumedWh: 150, regenWh: 10,
                    avgWhPerKm: 28, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 35, archiveReason: "manual"
                ),
                trackPoints: pts
            )
        }

        let commuteTrip = makeGpsTrip(id: "commute", latBase: 31.20)
        let mountainTrip = makeGpsTrip(id: "mountain", latBase: 31.50)
        let meta: [String: RideTripSidecarMetadata] = [
            "commute": RideTripSidecarMetadata(tags: ["通勤"]),
            "mountain": RideTripSidecarMetadata(tags: ["跑山"])
        ]

        let filteredReport = RidePeriodicReportEngine.generateReport(
            trips: [commuteTrip, mountainTrip],
            periodKey: RideReportPeriodKey(kind: .month, year: 2026, ordinal: 5),
            filter: RideHistoryFilter(vehicleOrTag: "通勤"),
            metadataByTripId: meta,
            referenceDate: day,
            timeZone: tz
        )
        XCTAssertEqual(filteredReport.matchedTripIds, ["commute"])

        // Recomputing footprint from matchedTrips snapshot with privacy toggled off must STILL exclude "mountain"
        let matchedSet = Set(filteredReport.matchedTripIds)
        let snapshotTrips = [commuteTrip, mountainTrip].filter { matchedSet.contains($0.id) }
        let unmaskedFp = RidePeriodicReportEngine.buildFootprint(trips: snapshotTrips, maskStartEnd: false)
        XCTAssertEqual(unmaskedFp.tracks.map(\.tripId), ["commute"])
    }

    func testREPORT03_ElectricityCostToggleAndParityWithHistoryAnalyzer() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 8))!

        // Include one valid-energy trip and one tiny <0.1km invalid-distance trip with residual Wh
        let validTrip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "v1", startedAt: day.timeIntervalSince1970, endedAt: day.timeIntervalSince1970 + 1200,
                distanceKm: 10.0, durationSec: 1200, maxSpeedKmh: 45, avgSpeedKmh: 30,
                peakPowerWatts: 2000, peakRegenWatts: 200, consumedWh: 350, regenWh: 50,
                avgWhPerKm: 30, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 38, archiveReason: "manual"
            ),
            trackPoints: []
        )
        let tinyTrip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "tiny", startedAt: day.timeIntervalSince1970 + 3600, endedAt: day.timeIntervalSince1970 + 3660,
                distanceKm: 0.05, durationSec: 60, maxSpeedKmh: 10, avgSpeedKmh: 5,
                peakPowerWatts: 500, peakRegenWatts: 0, consumedWh: 50, regenWh: 0,
                avgWhPerKm: nil, maxCellDeltaMv: 15, maxCellTempC: 28, maxMosTempC: 32, archiveReason: "manual"
            ),
            trackPoints: []
        )

        let key = RideReportPeriodKey(kind: .month, year: 2026, ordinal: 6)
        let enabledReport = RidePeriodicReportEngine.generateReport(
            trips: [validTrip, tinyTrip],
            periodKey: key,
            electricityPricePerKwh: 1.60,
            chargingEfficiency: 0.88,
            enableElectricityCost: true,
            referenceDate: day,
            timeZone: tz
        )
        let historyReport = RideHistoryAnalyzer.analyze(
            trips: [validTrip, tinyTrip],
            period: .month,
            referenceDate: day,
            calendar: cal,
            electricityPricePerKwh: 1.60,
            chargingEfficiency: 0.88
        )
        // Exact parity with RideHistoryAnalyzer (excludes tiny <0.1 km trip's 50 Wh)
        XCTAssertEqual(
            enabledReport.energyAndCost.gridSideCostYuan ?? -1,
            historyReport.current.estimatedElectricityCostYuan ?? -2,
            accuracy: 1e-6
        )

        // Disabled electricity cost -> both battery & grid cost MUST be nil
        let disabledReport = RidePeriodicReportEngine.generateReport(
            trips: [validTrip, tinyTrip],
            periodKey: key,
            electricityPricePerKwh: 1.60,
            chargingEfficiency: 0.88,
            enableElectricityCost: false,
            referenceDate: day,
            timeZone: tz
        )
        XCTAssertNil(disabledReport.energyAndCost.batterySideCostYuan)
        XCTAssertNil(disabledReport.energyAndCost.gridSideCostYuan)
    }

    func testREPORT04_HistoricalPRStrictlyUsesPriorBaselineNoTiesAndImmuneToFutureRides() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let jan = cal.date(from: DateComponents(year: 2026, month: 1, day: 10, hour: 9))!
        let feb = cal.date(from: DateComponents(year: 2026, month: 2, day: 10, hour: 9))!
        let mar = cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 9))!
        let apr = cal.date(from: DateComponents(year: 2026, month: 4, day: 10, hour: 9))!

        func trip(id: String, at date: Date, dist: Double, maxSpd: Double, peakP: Double, whKm: Double) -> RecordedTrip {
            RecordedTrip(
                summary: CustomTripArchiveSummary(
                    id: id, startedAt: date.timeIntervalSince1970, endedAt: date.timeIntervalSince1970 + 1200,
                    distanceKm: dist, durationSec: 1200, maxSpeedKmh: maxSpd, avgSpeedKmh: 30,
                    peakPowerWatts: peakP, peakRegenWatts: 100, consumedWh: dist * whKm + 20, regenWh: 20,
                    avgWhPerKm: whKm, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 36, archiveReason: "manual"
                ),
                trackPoints: []
            )
        }

        // Jan: first baseline (10 km, 40 km/h, 2000 W, 35 Wh/km)
        // Feb: strictly breaks Jan (15 km, 48 km/h, 2500 W, 30 Wh/km) -> MUST be NEW PR even after Apr's bigger ride!
        // Mar: ties Feb exactly (15 km, 48 km/h, 2500 W, 30 Wh/km) -> ties must NOT be NEW PR!
        // Apr: future bigger ride (30 km, 60 km/h, 3500 W, 22 Wh/km) -> must NOT erase Feb's historical NEW PR!
        let allTrips = [
            trip(id: "jan", at: jan, dist: 10, maxSpd: 40, peakP: 2000, whKm: 35),
            trip(id: "feb", at: feb, dist: 15, maxSpd: 48, peakP: 2500, whKm: 30),
            trip(id: "mar", at: mar, dist: 15, maxSpd: 48, peakP: 2500, whKm: 30),
            trip(id: "apr", at: apr, dist: 30, maxSpd: 60, peakP: 3500, whKm: 22)
        ]

        let febReport = RidePeriodicReportEngine.generateReport(
            trips: allTrips,
            periodKey: RideReportPeriodKey(kind: .month, year: 2026, ordinal: 2),
            referenceDate: apr,
            timeZone: tz
        )
        // REPORT-06: Explicitly assert all 5 personal record categories exist (preventing vacuous loop pass)
        let expectedPRIds: Set<String> = [
            "longest_distance", "longest_day_distance", "highest_speed", "highest_power", "lowest_efficiency"
        ]
        XCTAssertEqual(Set(febReport.personalRecords.map(\.id)), expectedPRIds)
        for rec in febReport.personalRecords {
            XCTAssertTrue(rec.isAllTimePR, "Feb \(rec.id) strictly beat Jan and must remain NEW PR despite Apr ride")
        }

        let marReport = RidePeriodicReportEngine.generateReport(
            trips: allTrips,
            periodKey: RideReportPeriodKey(kind: .month, year: 2026, ordinal: 3),
            referenceDate: apr,
            timeZone: tz
        )
        XCTAssertEqual(Set(marReport.personalRecords.map(\.id)), expectedPRIds)
        for rec in marReport.personalRecords {
            XCTAssertFalse(rec.isAllTimePR, "Mar \(rec.id) only tied Feb and must NOT be marked NEW PR")
        }
    }

    // MARK: - Mandatory End-to-End Scenarios 10 & 11 (REPORT-05 / REPORT-06)

    /// Scenario 10: Trip A has tag "通勤", Trip B has vehicleSnapshotName == "通勤" & tag "跑山".
    /// Filtering by strict tag "通勤" MUST include ONLY Trip A across summary, index, records, and poster footprint.
    func testScenario10_StrictTagFilterExcludesSameNamedVehicleTrip() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 7, day: 12, hour: 8))!

        func makeTrip(id: String, lat: Double, dist: Double) -> RecordedTrip {
            let pts = (0...15).map { i in
                TripTrackPoint(timestamp: day.timeIntervalSince1970 + Double(i * 10), latitude: lat + Double(i) * 0.001, longitude: 121.47, speedKmh: 30)
            }
            return RecordedTrip(
                summary: CustomTripArchiveSummary(
                    id: id, startedAt: day.timeIntervalSince1970, endedAt: day.timeIntervalSince1970 + 150,
                    distanceKm: dist, durationSec: 150, maxSpeedKmh: 42, avgSpeedKmh: 30,
                    peakPowerWatts: 1800, peakRegenWatts: 100, consumedWh: 150, regenWh: 10,
                    avgWhPerKm: 28, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 35, archiveReason: "manual"
                ),
                trackPoints: pts
            )
        }

        let tripA = makeTrip(id: "trip-A", lat: 31.20, dist: 6.0)
        let tripB = makeTrip(id: "trip-B", lat: 31.60, dist: 14.0)
        let meta: [String: RideTripSidecarMetadata] = [
            "trip-A": RideTripSidecarMetadata(tags: ["通勤"], vehicleSnapshotName: "九号E300P"),
            "trip-B": RideTripSidecarMetadata(tags: ["跑山"], vehicleSnapshotName: "通勤")
        ]

        let strictFilter = RideHistoryFilter(tag: "通勤")
        let key = RideReportPeriodKey(kind: .month, year: 2026, ordinal: 7)
        let index = RidePeriodicReportEngine.availablePeriods(
            trips: [tripA, tripB], kind: .month, filter: strictFilter, metadataByTripId: meta, referenceDate: day, timeZone: tz
        )
        XCTAssertEqual(index.first?.tripCount, 1)
        XCTAssertEqual(index.first?.totalDistanceKm ?? -1, 6.0, accuracy: 1e-4)

        let report = RidePeriodicReportEngine.generateReport(
            trips: [tripA, tripB], periodKey: key, filter: strictFilter, metadataByTripId: meta, referenceDate: day, timeZone: tz
        )
        XCTAssertEqual(report.matchedTripIds, ["trip-A"])
        XCTAssertEqual(report.summary.totalDistanceKm, 6.0, accuracy: 1e-4)
        XCTAssertEqual(report.footprint.tracks.map(\.tripId), ["trip-A"])
    }

    /// Scenario 11: Same count, ID, updatedAt, distance, and energy — mutating ONLY track or maxSpeed MUST refresh report & footprint.
    func testScenario11_SameMetadataTripReplacingTrackOrMaxSpeedRefreshesReportAndFootprint() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 8, day: 1, hour: 9))!
        let ts = day.timeIntervalSince1970

        let track1 = (0...15).map { i in TripTrackPoint(timestamp: ts + Double(i * 10), latitude: 31.10 + Double(i) * 0.001, longitude: 121.40, speedKmh: 35) }
        let track2 = (0...15).map { i in TripTrackPoint(timestamp: ts + Double(i * 10), latitude: 31.80 + Double(i) * 0.001, longitude: 121.90, speedKmh: 55) }

        let v1 = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "same-id", startedAt: ts, endedAt: ts + 600, distanceKm: 10.0, durationSec: 600,
                maxSpeedKmh: 45.0, avgSpeedKmh: 30.0, peakPowerWatts: 2000, peakRegenWatts: 100,
                consumedWh: 300, regenWh: 20, avgWhPerKm: 28, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 35,
                archiveReason: "manual", updatedAt: ts + 700
            ),
            trackPoints: track1
        )
        let v2 = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "same-id", startedAt: ts, endedAt: ts + 600, distanceKm: 10.0, durationSec: 600,
                maxSpeedKmh: 62.0, avgSpeedKmh: 30.0, peakPowerWatts: 2000, peakRegenWatts: 100,
                consumedWh: 300, regenWh: 20, avgWhPerKm: 28, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 35,
                archiveReason: "manual", updatedAt: ts + 700
            ),
            trackPoints: track2
        )

        let key = RideReportPeriodKey(kind: .month, year: 2026, ordinal: 8)
        let r1 = RidePeriodicReportEngine.generateReport(trips: [v1], periodKey: key, maskFootprintStartEnd: false, referenceDate: day, timeZone: tz)
        let r2 = RidePeriodicReportEngine.generateReport(trips: [v2], periodKey: key, maskFootprintStartEnd: false, referenceDate: day, timeZone: tz)

        XCTAssertEqual(r1.summary.maxSpeedKmh ?? -1, 45.0, accuracy: 1e-4)
        XCTAssertEqual(r2.summary.maxSpeedKmh ?? -1, 62.0, accuracy: 1e-4)
        XCTAssertLessThan(r1.footprint.minLatitude ?? 99, 31.2)
        XCTAssertGreaterThan(r2.footprint.minLatitude ?? 0, 31.7)
    }

    // MARK: - Round 4 Mandatory Regression Scenarios 11 & 12 (REPORT-07)

    /// Round 4 Scenario 11 (REPORT-07 exact acceptance):
    /// Start at home (0m), ride east to 400m (exits 300m circle), loop back past home (100m, re-enters circle),
    /// then ride west to 1000m (exits circle again).
    /// Masked helper, periodic report footprint, AND downsampled segments MUST preserve 2 disconnected segments
    /// and NEVER draw a straight line crossing the 300m privacy circle.
    func testRound4_Scenario11_PrivacyMaskingBreaksSegmentsWithoutCrossingCircle() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 5, hour: 9))!
        let ts = day.timeIntervalSince1970

        let homeLat = 31.2300
        let homeLon = 121.4700
        // At lat ~31.23, 1 deg lon ≈ 95,070 m -> 50 m ≈ 0.0005259 deg
        let lonPer50m = 50.0 / (111_195.0 * cos(homeLat * .pi / 180.0))

        // Build path: 0m -> +400m (east, 8 steps) -> back to 0m (8 steps) -> -1000m (west, 20 steps) -> +200m end?
        // End at -1000m (west) so start privacy circle is at 0m and end privacy circle is at -1000m.
        // East excursion (+350m..+400m..+350m) is outside both circles; west leg (-350m..-650m) is outside both circles.
        var offsets50m: [Int] = []
        offsets50m.append(contentsOf: 0...8)          // 0m -> +400m
        offsets50m.append(contentsOf: (0...7).reversed()) // +350m -> 0m (re-enters home circle)
        offsets50m.append(contentsOf: stride(from: -1, through: -20, by: -1)) // -50m -> -1000m

        let pts = offsets50m.enumerated().map { idx, step in
            TripTrackPoint(
                timestamp: ts + Double(idx * 5),
                latitude: homeLat,
                longitude: homeLon + Double(step) * lonPer50m,
                speedKmh: 25
            )
        }

        // 1. Direct helper verification
        let rawSegments = RideSharePrivacyHelper.maskedSegments(from: pts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertEqual(rawSegments.count, 2, "East excursion and west leg must be 2 disconnected segments")

        // 2. Full report & footprint pipeline (including per-segment downsampling)
        let trip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "loop-home", startedAt: ts, endedAt: ts + Double(pts.count * 5),
                distanceKm: 1.8, durationSec: Double(pts.count * 5), maxSpeedKmh: 30, avgSpeedKmh: 25,
                peakPowerWatts: 1200, peakRegenWatts: 50, consumedWh: 60, regenWh: 5,
                avgWhPerKm: 30, maxCellDeltaMv: 18, maxCellTempC: 28, maxMosTempC: 33, archiveReason: "manual"
            ),
            trackPoints: pts
        )
        let key = RideReportPeriodKey(kind: .month, year: 2026, ordinal: 9)
        let report = RidePeriodicReportEngine.generateReport(
            trips: [trip], periodKey: key, maskFootprintStartEnd: true, referenceDate: day, timeZone: tz
        )
        XCTAssertEqual(report.footprint.tracks.count, 1)
        let track = report.footprint.tracks[0]
        XCTAssertEqual(track.segments.count, 2, "Downsampled footprint track must preserve 2 disconnected segments")

        // Verify NO consecutive pair within ANY segment crosses within 300m of start (home) or end (-1000m)
        let startCoord = (homeLat, homeLon)
        let endCoord = (homeLat, homeLon - 20.0 * lonPer50m)
        for seg in track.segments {
            XCTAssertGreaterThanOrEqual(seg.count, 2)
            for i in 1..<seg.count {
                let a = (seg[i - 1].latitude, seg[i - 1].longitude)
                let b = (seg[i].latitude, seg[i].longitude)
                let distToStart = RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: startCoord, segStart: a, segEnd: b)
                let distToEnd = RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: endCoord, segStart: a, segEnd: b)
                XCTAssertGreaterThan(distToStart, 300.0, "Visible segment must NEVER bridge across start privacy circle")
                XCTAssertGreaterThan(distToEnd, 300.0, "Visible segment must NEVER bridge across end privacy circle")
            }
        }
    }

    /// Round 4 Scenario 12 (REPORT-07):
    /// (a) Chord between two outside points crossing the 300m privacy circle is broken;
    /// (b) Short trip fully inside 300m circle is hidden (never falls back to raw track);
    /// (c) Privacy toggle on/off preserves strict matchedTripIds and tag/vehicle isolation.
    func testRound4_Scenario12_ChordCrossingCircleShortTripHiddenToggleAndTagIsolation() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 10, hour: 9))!
        let ts = day.timeIntervalSince1970

        let homeLat = 31.2300
        let homeLon = 121.4700
        let lonPer1m = 1.0 / (111_195.0 * cos(homeLat * .pi / 180.0))

        // (a) Sparse GPS points: start 0m, +400m, +450m, then next sample jumps straight to -400m, -450m, -1000m (end).
        // The chord (+450m -> -400m) connects two outside points but slices directly through home (0m)!
        let chordOffsetsMeters: [Double] = [0, 400, 450, -400, -450, -1000]
        let chordPts = chordOffsetsMeters.enumerated().map { idx, m in
            TripTrackPoint(timestamp: ts + Double(idx * 20), latitude: homeLat, longitude: homeLon + m * lonPer1m, speedKmh: 30)
        }
        let chordSegments = RideSharePrivacyHelper.maskedSegments(from: chordPts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertEqual(chordSegments.count, 2, "Chord connecting two outside points across 300m circle must be broken into 2 segments")
        XCTAssertEqual(chordSegments[0].count, 2) // +400m, +450m
        XCTAssertEqual(chordSegments[1].count, 2) // -400m, -450m

        // (b) Short trip fully inside 300m circle (0m -> 200m) -> hidden, NEVER falls back to raw points
        let shortPts = (0...4).map { i in
            TripTrackPoint(timestamp: ts + Double(i * 10), latitude: homeLat, longitude: homeLon + Double(i * 50) * lonPer1m, speedKmh: 18)
        }
        XCTAssertTrue(RideSharePrivacyHelper.maskedSegments(from: shortPts, maskStartEndRegion: true, maskRadiusMeters: 300.0).isEmpty)

        let shortTrip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "short-commute", startedAt: ts, endedAt: ts + 40,
                distanceKm: 0.2, durationSec: 40, maxSpeedKmh: 20, avgSpeedKmh: 18,
                peakPowerWatts: 500, peakRegenWatts: 0, consumedWh: 10, regenWh: 0,
                avgWhPerKm: 50, maxCellDeltaMv: 15, maxCellTempC: 25, maxMosTempC: 30, archiveReason: "manual"
            ),
            trackPoints: shortPts
        )
        let otherVehicleTrip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "other-veh", startedAt: ts + 3600, endedAt: ts + 4200,
                distanceKm: 5.0, durationSec: 600, maxSpeedKmh: 40, avgSpeedKmh: 30,
                peakPowerWatts: 1800, peakRegenWatts: 50, consumedWh: 150, regenWh: 10,
                avgWhPerKm: 28, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 35, archiveReason: "manual"
            ),
            trackPoints: chordPts
        )
        let meta: [String: RideTripSidecarMetadata] = [
            "short-commute": RideTripSidecarMetadata(tags: ["通勤"], vehicleSnapshotName: "九号E300P"),
            "other-veh": RideTripSidecarMetadata(tags: ["跑山"], vehicleSnapshotName: "通勤")
        ]

        let key = RideReportPeriodKey(kind: .month, year: 2026, ordinal: 9)
        let strictFilter = RideHistoryFilter(tag: "通勤")

        // Masked ON: short trip hidden, matchedTripIds strictly ["short-commute"] (never leaks "other-veh")
        let maskedReport = RidePeriodicReportEngine.generateReport(
            trips: [shortTrip, otherVehicleTrip], periodKey: key, filter: strictFilter,
            metadataByTripId: meta, maskFootprintStartEnd: true, referenceDate: day, timeZone: tz
        )
        XCTAssertEqual(maskedReport.matchedTripIds, ["short-commute"])
        XCTAssertTrue(maskedReport.footprint.tracks.isEmpty)
        XCTAssertEqual(maskedReport.footprint.privacyMaskedHiddenCount, 1)

        // Masked OFF: same strict matchedTripIds, now exposes short trip's single unmasked segment
        let unmaskedReport = RidePeriodicReportEngine.generateReport(
            trips: [shortTrip, otherVehicleTrip], periodKey: key, filter: strictFilter,
            metadataByTripId: meta, maskFootprintStartEnd: false, referenceDate: day, timeZone: tz
        )
        XCTAssertEqual(unmaskedReport.matchedTripIds, ["short-commute"])
        XCTAssertEqual(unmaskedReport.footprint.tracks.count, 1)
        XCTAssertEqual(unmaskedReport.footprint.tracks[0].segments.count, 1)
        XCTAssertEqual(unmaskedReport.footprint.privacyMaskedHiddenCount, 0)
    }

    // MARK: - Round 5 Mandatory Regression Scenarios (#11 - #12)

    // MARK: - Round 5 Mandatory Regression Scenarios (11–12)

    /// Round 5 Scenario 11 (REPORT-08A):
    /// Real downsampling trajectory with >60 visible points (~165 points) including a radius ~310m arc
    /// wrapping tightly around the start privacy circle.
    /// Asserts downsampling actually triggers AND every final emitted segment edge stays strictly > 300m
    /// from BOTH start and end privacy centers.
    func testRound5_Scenario11_FootprintDownsamplingNeverCutsAcross300mPrivacyCircle() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 8))!
        let ts = day.timeIntervalSince1970

        let startLat = 31.2300
        let startLon = 121.4700
        let metersPerDegLat = 111_195.0
        let metersPerDegLon = metersPerDegLat * cos(startLat * .pi / 180.0)

        func pt(eastMeters: Double, northMeters: Double, idx: Int) -> TripTrackPoint {
            TripTrackPoint(
                timestamp: ts + Double(idx * 5),
                latitude: startLat + northMeters / metersPerDegLat,
                longitude: startLon + eastMeters / metersPerDegLon,
                speedKmh: 28
            )
        }

        // Build >160 points:
        // 1) Start at (0, 0), exit east to (310, 0)
        // 2) Sweep a 240-degree arc of radius 310m around start (120 dense points, all outside 300m circle!)
        // 3) Continue straight away to end at (-2500m, -500m) (45 points)
        var rawPoints: [TripTrackPoint] = []
        rawPoints.append(pt(eastMeters: 0, northMeters: 0, idx: 0))
        rawPoints.append(pt(eastMeters: 150, northMeters: 0, idx: 1))
        rawPoints.append(pt(eastMeters: 310, northMeters: 0, idx: 2))
        let arcCount = 120
        for i in 1...arcCount {
            let angle = (Double(i) / Double(arcCount)) * (4.0 * .pi / 3.0) // 0 .. 240 deg
            let e = 310.0 * cos(angle)
            let n = 310.0 * sin(angle)
            rawPoints.append(pt(eastMeters: e, northMeters: n, idx: rawPoints.count))
        }
        for i in 1...45 {
            let e = -155.0 - Double(i) * 50.0
            let n = -268.0 - Double(i) * 5.0
            rawPoints.append(pt(eastMeters: e, northMeters: n, idx: rawPoints.count))
        }

        // Verify pre-downsampling visible points clearly exceed 60
        let rawMasked = RideSharePrivacyHelper.maskedSegments(from: rawPoints, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        let rawVisiblePointCount = rawMasked.reduce(0) { $0 + $1.count }
        XCTAssertGreaterThan(rawVisiblePointCount, 120, "Test trajectory must have >> 60 visible points before downsampling")

        let trip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "arc-downsample-r5", startedAt: ts, endedAt: ts + Double(rawPoints.count * 5),
                distanceKm: 4.5, durationSec: Double(rawPoints.count * 5), maxSpeedKmh: 35, avgSpeedKmh: 28,
                peakPowerWatts: 1500, peakRegenWatts: 40, consumedWh: 120, regenWh: 5,
                avgWhPerKm: 26, maxCellDeltaMv: 18, maxCellTempC: 28, maxMosTempC: 34, archiveReason: "manual"
            ),
            trackPoints: rawPoints
        )

        let key = RideReportPeriodKey(kind: .month, year: 2026, ordinal: 9)
        let report = RidePeriodicReportEngine.generateReport(
            trips: [trip], periodKey: key, filter: RideHistoryFilter(),
            metadataByTripId: [:], maskFootprintStartEnd: true, referenceDate: day, timeZone: tz
        )
        XCTAssertEqual(report.footprint.tracks.count, 1)
        let track = report.footprint.tracks[0]
        let finalPointCount = track.segments.reduce(0) { $0 + $1.count }
        XCTAssertGreaterThan(finalPointCount, 2)
        XCTAssertLessThan(finalPointCount, rawVisiblePointCount, "Downsampling MUST actually trigger on >60 visible points")
        XCTAssertLessThanOrEqual(finalPointCount, 60, "Downsampled track must stay within footprint point budget")

        let startCenter = (rawPoints.first!.latitude, rawPoints.first!.longitude)
        let endCenter = (rawPoints.last!.latitude, rawPoints.last!.longitude)
        for seg in track.segments {
            XCTAssertGreaterThanOrEqual(seg.count, 2)
            for i in 0..<(seg.count - 1) {
                let a = (seg[i].latitude, seg[i].longitude)
                let b = (seg[i + 1].latitude, seg[i + 1].longitude)
                let distStart = RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: startCenter, segStart: a, segEnd: b)
                let distEnd = RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: endCenter, segStart: a, segEnd: b)
                XCTAssertGreaterThan(distStart, 300.0, "Final downsampled chord MUST stay outside start 300m privacy circle (got \(distStart)m)")
                XCTAssertGreaterThan(distEnd, 300.0, "Final downsampled chord MUST stay outside end 300m privacy circle (got \(distEnd)m)")
            }
        }
    }

    /// Round 5 Scenario 12 (REPORT-08B):
    /// Single-trip share poster & periodic report poster both preserve independent masked segments across:
    /// backtrack crossing circle, outside chord crossing circle, short trip fully hidden, privacy toggle on/off,
    /// and map backdrop on/off state machine without ever bridging masked gaps.
    func testRound5_Scenario12_PosterMultiSegmentMaskingPreventsBridgingAndHonorsToggle() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 18, hour: 10))!
        let ts = day.timeIntervalSince1970

        let homeLat = 31.2300
        let homeLon = 121.4700
        let lonPer1m = 1.0 / (111_195.0 * cos(homeLat * .pi / 180.0))

        // 1. Backtrack crossing home circle: 0m -> 500m -> 900m -> back through 0m -> -500m -> -1200m
        let backtrackOffsets: [Double] = [0, 200, 500, 900, 500, 100, -500, -800, -1200]
        let backtrackPts = backtrackOffsets.enumerated().map { idx, m in
            TripTrackPoint(timestamp: ts + Double(idx * 10), latitude: homeLat, longitude: homeLon + m * lonPer1m, speedKmh: 25)
        }
        let singleBacktrackSegs = RideSharePrivacyHelper.maskedSegments(from: backtrackPts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertEqual(singleBacktrackSegs.count, 2, "Single-trip poster segments must remain split across backtrack through start circle")
        for seg in singleBacktrackSegs {
            for i in 0..<(seg.count - 1) {
                let dStart = RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: (homeLat, homeLon), segStart: seg[i], segEnd: seg[i + 1])
                XCTAssertGreaterThan(dStart, 300.0)
            }
        }

        // 2. Outside chord crossing circle: +420m -> -420m directly across 0m
        let chordOffsets: [Double] = [0, 380, 420, -420, -480, -1100]
        let chordPts = chordOffsets.enumerated().map { idx, m in
            TripTrackPoint(timestamp: ts + Double(idx * 15), latitude: homeLat, longitude: homeLon + m * lonPer1m, speedKmh: 30)
        }
        let singleChordSegs = RideSharePrivacyHelper.maskedSegments(from: chordPts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertEqual(singleChordSegs.count, 2, "Outside chord cutting across 300m circle must be split for single-trip poster")

        // 3. Short trip inside 300m: hidden when masked ON, visible as 1 segment when masked OFF
        let shortPts = [0.0, 80.0, 160.0, 220.0].enumerated().map { idx, m in
            TripTrackPoint(timestamp: ts + Double(idx * 10), latitude: homeLat, longitude: homeLon + m * lonPer1m, speedKmh: 15)
        }
        XCTAssertTrue(RideSharePrivacyHelper.maskedSegments(from: shortPts, maskStartEndRegion: true, maskRadiusMeters: 300.0).isEmpty)
        XCTAssertEqual(RideSharePrivacyHelper.maskedSegments(from: shortPts, maskStartEndRegion: false, maskRadiusMeters: 300.0).count, 1)

        // 4. Map backdrop state machine (ON vs OFF, hidden short trip vs visible multi-segment)
        var backdropSM = TripSharePosterBackdropStateMachine()
        let flatVisibleCount = singleBacktrackSegs.reduce(0) { $0 + $1.count }
        let reqOn = backdropSM.beginRequest(showMapBackdrop: true, maskedCoordCount: flatVisibleCount)
        XCTAssertNotNil(reqOn)
        XCTAssertEqual(backdropSM.exportReadiness, .loadingMap)
        XCTAssertTrue(backdropSM.completeSuccess(requestID: reqOn!))
        XCTAssertTrue(backdropSM.canDisplayMapBackdrop)
        XCTAssertEqual(backdropSM.exportReadiness, .readyWithMap)

        XCTAssertNil(backdropSM.beginRequest(showMapBackdrop: false, maskedCoordCount: flatVisibleCount))
        XCTAssertFalse(backdropSM.canDisplayMapBackdrop)
        XCTAssertEqual(backdropSM.exportReadiness, .readyVectorOnly)

        XCTAssertNil(backdropSM.beginRequest(showMapBackdrop: true, maskedCoordCount: 0))
        XCTAssertFalse(backdropSM.canDisplayMapBackdrop)

        // 5. Periodic report parity on the exact same backtrack + chord + short trips
        func makeTrip(_ id: String, pts: [TripTrackPoint]) -> RecordedTrip {
            RecordedTrip(
                summary: CustomTripArchiveSummary(
                    id: id, startedAt: ts, endedAt: ts + 200, distanceKm: 2.0, durationSec: 200,
                    maxSpeedKmh: 30, avgSpeedKmh: 24, peakPowerWatts: 1200, peakRegenWatts: 30,
                    consumedWh: 60, regenWh: 2, avgWhPerKm: 30, maxCellDeltaMv: 15,
                    maxCellTempC: 26, maxMosTempC: 32, archiveReason: "manual"
                ),
                trackPoints: pts
            )
        }
        let key = RideReportPeriodKey(kind: .month, year: 2026, ordinal: 9)
        let periodicMasked = RidePeriodicReportEngine.generateReport(
            trips: [makeTrip("bt", pts: backtrackPts), makeTrip("ch", pts: chordPts), makeTrip("sh", pts: shortPts)],
            periodKey: key, filter: RideHistoryFilter(), metadataByTripId: [:],
            maskFootprintStartEnd: true, referenceDate: day, timeZone: tz
        )
        XCTAssertEqual(periodicMasked.footprint.includedTripCount, 2)
        XCTAssertEqual(periodicMasked.footprint.privacyMaskedHiddenCount, 1)
        XCTAssertEqual(periodicMasked.footprint.tracks.first(where: { $0.tripId == "bt" })?.segments.count, 2)
        XCTAssertEqual(periodicMasked.footprint.tracks.first(where: { $0.tripId == "ch" })?.segments.count, 2)

        let periodicUnmasked = RidePeriodicReportEngine.generateReport(
            trips: [makeTrip("bt", pts: backtrackPts), makeTrip("ch", pts: chordPts), makeTrip("sh", pts: shortPts)],
            periodKey: key, filter: RideHistoryFilter(), metadataByTripId: [:],
            maskFootprintStartEnd: false, referenceDate: day, timeZone: tz
        )
        XCTAssertEqual(periodicUnmasked.footprint.includedTripCount, 3)
        XCTAssertEqual(periodicUnmasked.footprint.privacyMaskedHiddenCount, 0)
    }

    // MARK: - Round 6 Mandatory Regression Scenarios 11–12 (REPORT-09)

    /// Independent reference great-circle cross-track/endpoint distance calculator (using Haversine + spherical law of sines)
    /// — intentionally independent of `RideSharePrivacyHelper.pointToSegmentDistanceMeters` to avoid self-referential test bias.
    private static func independentSphericalMinDistanceMeters(
        center: (Double, Double),
        a: (Double, Double),
        b: (Double, Double)
    ) -> Double {
        let r = 6_371_000.0
        func toRad(_ deg: Double) -> Double { deg * .pi / 180.0 }
        func haversine(_ p1: (Double, Double), _ p2: (Double, Double)) -> Double {
            let dLat = toRad(p2.0 - p1.0)
            let dLon = toRad(p2.1 - p1.1)
            let lat1 = toRad(p1.0)
            let lat2 = toRad(p2.0)
            let s = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
            return 2.0 * r * asin(min(1.0, sqrt(max(0.0, s))))
        }
        // Dense geodesic sampling along the shortest great-circle arc A -> B (200 samples) as an independent geometric oracle.
        let lat1 = toRad(a.0), lon1 = toRad(a.1)
        let lat2 = toRad(b.0), lon2 = toRad(b.1)
        let x1 = cos(lat1) * cos(lon1), y1 = cos(lat1) * sin(lon1), z1 = sin(lat1)
        let x2 = cos(lat2) * cos(lon2), y2 = cos(lat2) * sin(lon2), z2 = sin(lat2)
        var minDist = min(haversine(center, a), haversine(center, b))
        let steps = 200
        for i in 1..<steps {
            let f = Double(i) / Double(steps)
            let x = (1 - f) * x1 + f * x2
            let y = (1 - f) * y1 + f * y2
            let z = (1 - f) * z1 + f * z2
            let n = sqrt(x * x + y * y + z * z)
            guard n > 1e-12 else { continue }
            let lat = asin(max(-1.0, min(1.0, z / n))) * 180.0 / .pi
            let lon = atan2(y / n, x / n) * 180.0 / .pi
            minDist = min(minDist, haversine(center, (lat, lon)))
        }
        return minDist
    }

    /// Round 6 Scenario 11 (REPORT-09):
    /// Mandatory high-latitude counterexample at 85°N:
    /// Start center (85.000, 10.000), A (84.996, 10.030), B (85.004, 10.030), End (85.020, 10.000).
    /// Both A and B are outside 300m, but segment A->B passes ~291m from start center (<=300m).
    /// BOTH single-trip `maskedSegments` and periodic report footprints MUST reject the crossing segment.
    func testRound6_Scenario11_HighLatitude85NPrivacyCircleRejectsCrossingChordInSingleAndPeriodic() {
        let startCenter = (85.000, 10.000)
        let ptA = (84.996, 10.030)
        let ptB = (85.004, 10.030)
        let endCenter = (85.020, 10.000)

        // Independent geometric oracle confirms both endpoints > 300m while chord min distance is ~291m <= 300m
        let oracleA = Self.independentSphericalMinDistanceMeters(center: startCenter, a: ptA, b: ptA)
        let oracleB = Self.independentSphericalMinDistanceMeters(center: startCenter, a: ptB, b: ptB)
        let oracleChord = Self.independentSphericalMinDistanceMeters(center: startCenter, a: ptA, b: ptB)
        XCTAssertGreaterThan(oracleA, 300.0)
        XCTAssertGreaterThan(oracleB, 300.0)
        XCTAssertLessThan(oracleChord, 295.0, "Independent oracle confirms 85°N chord enters 300m circle (~291m)")

        // Production spherical distance must agree closely with independent oracle (~291m, NOT ~334m)
        let prodDist = RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: startCenter, segStart: ptA, segEnd: ptB)
        XCTAssertEqual(prodDist, oracleChord, accuracy: 2.0)
        XCTAssertLessThanOrEqual(prodDist, 300.0)

        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 20, hour: 10))!
        let ts = day.timeIntervalSince1970

        let rawPts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: ts,      latitude: startCenter.0, longitude: startCenter.1, speedKmh: 20),
            TripTrackPoint(timestamp: ts + 20, latitude: 84.994,        longitude: 10.030,        speedKmh: 20),
            TripTrackPoint(timestamp: ts + 40, latitude: ptA.0,         longitude: ptA.1,         speedKmh: 20),
            TripTrackPoint(timestamp: ts + 60, latitude: ptB.0,         longitude: ptB.1,         speedKmh: 20),
            TripTrackPoint(timestamp: ts + 80, latitude: 85.008,        longitude: 10.030,        speedKmh: 20),
            TripTrackPoint(timestamp: ts + 100, latitude: endCenter.0,  longitude: endCenter.1,   speedKmh: 20)
        ]

        // Single-trip poster segments
        let singleSegs = RideSharePrivacyHelper.maskedSegments(from: rawPts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertEqual(singleSegs.count, 2, "85°N chord A->B crossing 300m circle must split segment")
        for seg in singleSegs {
            for i in 0..<(seg.count - 1) {
                let dStart = Self.independentSphericalMinDistanceMeters(center: startCenter, a: seg[i], b: seg[i + 1])
                let dEnd = Self.independentSphericalMinDistanceMeters(center: endCenter, a: seg[i], b: seg[i + 1])
                XCTAssertGreaterThan(dStart, 300.0)
                XCTAssertGreaterThan(dEnd, 300.0)
            }
        }

        // Periodic report footprint segments
        let trip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "high-lat-85n", startedAt: ts, endedAt: ts + 100, distanceKm: 2.5, durationSec: 100,
                maxSpeedKmh: 25, avgSpeedKmh: 20, peakPowerWatts: 900, peakRegenWatts: 0,
                consumedWh: 50, regenWh: 0, avgWhPerKm: 20, maxCellDeltaMv: 10, maxCellTempC: 20, maxMosTempC: 25, archiveReason: "manual"
            ),
            trackPoints: rawPts
        )
        let report = RidePeriodicReportEngine.generateReport(
            trips: [trip],
            periodKey: RideReportPeriodKey(kind: .month, year: 2026, ordinal: 9),
            filter: RideHistoryFilter(),
            metadataByTripId: [:],
            maskFootprintStartEnd: true,
            referenceDate: day,
            timeZone: tz
        )
        let fpTrack = report.footprint.tracks.first
        XCTAssertNotNil(fpTrack)
        for seg in fpTrack?.segments ?? [] {
            for i in 0..<(seg.count - 1) {
                let a = (seg[i].latitude, seg[i].longitude)
                let b = (seg[i + 1].latitude, seg[i + 1].longitude)
                XCTAssertGreaterThan(Self.independentSphericalMinDistanceMeters(center: startCenter, a: a, b: b), 300.0)
                XCTAssertGreaterThan(Self.independentSphericalMinDistanceMeters(center: endCenter, a: a, b: b), 300.0)
            }
        }
    }

    /// Round 6 Scenario 12 (REPORT-09):
    /// Normal latitude, high latitude, ±180° antimeridian crossing, exact 300m boundary, and >60-point
    /// high-latitude circular arc downsampling — all final visible chords verified with independent oracle.
    func testRound6_Scenario12_AntimeridianExact300mBoundaryAndHighLatDownsamplingStayOutsideCircle() {
        // 1. ±180° antimeridian crossing: center (0, 179.999), segment from (0.005, 179.9995) to (-0.005, -179.9995)
        //    passes ~111m east of center (<=300m) — naive planar lon diff would see ~360° and fail!
        let antiCenter = (0.0, 179.999)
        let antiA = (0.005, 179.9995)
        let antiB = (-0.005, -179.9995)
        let antiOracle = Self.independentSphericalMinDistanceMeters(center: antiCenter, a: antiA, b: antiB)
        let antiProd = RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: antiCenter, segStart: antiA, segEnd: antiB)
        XCTAssertLessThan(antiOracle, 150.0)
        XCTAssertEqual(antiProd, antiOracle, accuracy: 2.0)
        XCTAssertLessThanOrEqual(antiProd, 300.0)

        // 2. Exact ~300m boundary at normal latitude (31.23°N): 299m rejected, 305m accepted
        let normCenter = (31.2300, 121.4700)
        let degLonPerM = 1.0 / (111_195.0 * cos(31.2300 * .pi / 180.0))
        let near299 = RideSharePrivacyHelper.pointToSegmentDistanceMeters(
            point: normCenter,
            segStart: (31.2260, 121.4700 + 299.0 * degLonPerM),
            segEnd: (31.2340, 121.4700 + 299.0 * degLonPerM)
        )
        let far305 = RideSharePrivacyHelper.pointToSegmentDistanceMeters(
            point: normCenter,
            segStart: (31.2260, 121.4700 + 305.0 * degLonPerM),
            segEnd: (31.2340, 121.4700 + 305.0 * degLonPerM)
        )
        XCTAssertLessThanOrEqual(near299, 300.0)
        XCTAssertGreaterThan(far305, 300.0)

        // 3. >60-point high-latitude (85°N) 310m arc forcing real downsampling: all output chords > 300m by independent oracle
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 21, hour: 10))!
        let ts = day.timeIntervalSince1970
        let centerLat = 85.000
        let centerLon = 10.000
        let rMeters = 315.0
        let mPerDegLat = 111_195.0
        let mPerDegLon85 = 111_195.0 * cos(centerLat * .pi / 180.0)

        var pts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: ts, latitude: centerLat, longitude: centerLon, speedKmh: 20)
        ]
        for i in 0...110 {
            let theta = Double(i) / 110.0 * .pi // 180° semicircle at radius 315m around 85°N
            let lat = centerLat + (rMeters * sin(theta)) / mPerDegLat
            let lon = centerLon + (rMeters * cos(theta)) / mPerDegLon85
            pts.append(TripTrackPoint(timestamp: ts + Double(i + 1) * 2.0, latitude: lat, longitude: lon, speedKmh: 20))
        }
        let endLat = 85.018
        let endLon = 10.000
        pts.append(TripTrackPoint(timestamp: ts + 300.0, latitude: endLat, longitude: endLon, speedKmh: 20))

        let trip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "high-lat-arc-ds", startedAt: ts, endedAt: ts + 300, distanceKm: 3.0, durationSec: 300,
                maxSpeedKmh: 25, avgSpeedKmh: 20, peakPowerWatts: 900, peakRegenWatts: 0,
                consumedWh: 60, regenWh: 0, avgWhPerKm: 20, maxCellDeltaMv: 10, maxCellTempC: 20, maxMosTempC: 25, archiveReason: "manual"
            ),
            trackPoints: pts
        )
        let report = RidePeriodicReportEngine.generateReport(
            trips: [trip],
            periodKey: RideReportPeriodKey(kind: .month, year: 2026, ordinal: 9),
            filter: RideHistoryFilter(),
            metadataByTripId: [:],
            maskFootprintStartEnd: true,
            referenceDate: day,
            timeZone: tz
        )
        let fpTrack = report.footprint.tracks.first
        XCTAssertNotNil(fpTrack)
        let totalOutPts = fpTrack?.segments.reduce(0) { $0 + $1.count } ?? 0
        XCTAssertLessThanOrEqual(totalOutPts, 60, "Must trigger real downsampling (<=60 pts)")
        XCTAssertGreaterThanOrEqual(totalOutPts, 2)
        for seg in fpTrack?.segments ?? [] {
            for i in 0..<(seg.count - 1) {
                let a = (seg[i].latitude, seg[i].longitude)
                let b = (seg[i + 1].latitude, seg[i + 1].longitude)
                XCTAssertGreaterThan(Self.independentSphericalMinDistanceMeters(center: (centerLat, centerLon), a: a, b: b), 300.0)
                XCTAssertGreaterThan(Self.independentSphericalMinDistanceMeters(center: (endLat, endLon), a: a, b: b), 300.0)
            }
        }
    }

    // MARK: - Round 7 Mandatory Regressions (REPORT-10)

    /// Independent planar-canvas line distance verifier (200-step linear interpolation along the exact
    /// unwrapped `(lat(t), lon(t))` chord drawn by 2D vector canvases, evaluated with independent Haversine).
    private static func independentPlanarLineMinDistanceMeters(
        center: (Double, Double),
        a: (Double, Double),
        b: (Double, Double)
    ) -> Double {
        let dLat = b.0 - a.0
        var dLon = (b.1 - a.1).truncatingRemainder(dividingBy: 360.0)
        if dLon > 180.0 { dLon -= 360.0 }
        if dLon < -180.0 { dLon += 360.0 }
        var minDist = Double.infinity
        let steps = 200
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let lat = a.0 + t * dLat
            let lon = a.1 + t * dLon
            let d = TripGeoMath.haversineMeters(lat1: center.0, lon1: center.1, lat2: lat, lon2: lon)
            if d < minDist { minDist = d }
        }
        return minDist
    }

    /// Round 7 Scenario 9 (REPORT-10):
    /// Mandatory 85°N counterexample where geodesic great-circle arc is ~310m (>300m)
    /// while the constant-latitude planar canvas `addLine` chord dips to ~289m (<=300m).
    /// BOTH single-trip `maskedSegments` and periodic report footprints MUST reject the chord.
    func testRound7_Scenario09_85NGeodesicSafeButPlanarCanvasLineCrossingIsRejectedInSingleAndPeriodic() {
        let startCenter = (85.0000, 10.0000)
        let ptA = (85.0026, 9.5000)
        let ptB = (85.0026, 10.5000)
        let endCenter = (85.1000, 10.0000)

        // Independent verifiers confirm geodesic > 300m (~310m) while planar canvas line < 300m (~289m)
        let geodesicDist = Self.independentSphericalMinDistanceMeters(center: startCenter, a: ptA, b: ptB)
        let planarDist = Self.independentPlanarLineMinDistanceMeters(center: startCenter, a: ptA, b: ptB)
        XCTAssertGreaterThan(geodesicDist, 305.0, "Geodesic arc at 85°N curves north (~310m)")
        XCTAssertLessThan(planarDist, 295.0, "Planar constant-latitude canvas line dips inside 300m (~289m)")
        XCTAssertTrue(
            RideSharePrivacyHelper.segmentViolatesPrivacyCircle(
                segStart: ptA, segEnd: ptB, center: startCenter, maskRadiusMeters: 300.0
            )
        )

        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 21, hour: 10))!
        let ts = day.timeIntervalSince1970

        let pts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: ts,       latitude: startCenter.0, longitude: startCenter.1, speedKmh: 20),
            TripTrackPoint(timestamp: ts + 20,  latitude: 85.0050,       longitude: 9.4000,        speedKmh: 20),
            TripTrackPoint(timestamp: ts + 40,  latitude: ptA.0,         longitude: ptA.1,         speedKmh: 20),
            TripTrackPoint(timestamp: ts + 60,  latitude: ptB.0,         longitude: ptB.1,         speedKmh: 20),
            TripTrackPoint(timestamp: ts + 80,  latitude: 85.0150,       longitude: 10.5000,       speedKmh: 20),
            TripTrackPoint(timestamp: ts + 100, latitude: endCenter.0,   longitude: endCenter.1,   speedKmh: 20)
        ]

        // Single-trip poster segments
        let singleSegs = RideSharePrivacyHelper.maskedSegments(from: pts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertEqual(singleSegs.count, 2, "Planar-crossing A->B chord must split single-trip poster segments")
        for seg in singleSegs {
            for i in 0..<(seg.count - 1) {
                XCTAssertGreaterThan(Self.independentSphericalMinDistanceMeters(center: startCenter, a: seg[i], b: seg[i + 1]), 300.0)
                XCTAssertGreaterThan(Self.independentPlanarLineMinDistanceMeters(center: startCenter, a: seg[i], b: seg[i + 1]), 300.0)
                XCTAssertGreaterThan(Self.independentPlanarLineMinDistanceMeters(center: endCenter, a: seg[i], b: seg[i + 1]), 300.0)
            }
        }

        // Periodic report footprint segments
        let trip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "planar-85n-trap", startedAt: ts, endedAt: ts + 100, distanceKm: 12.0, durationSec: 100,
                maxSpeedKmh: 30, avgSpeedKmh: 20, peakPowerWatts: 900, peakRegenWatts: 0,
                consumedWh: 100, regenWh: 0, avgWhPerKm: 20, maxCellDeltaMv: 10, maxCellTempC: 20, maxMosTempC: 25, archiveReason: "manual"
            ),
            trackPoints: pts
        )
        let report = RidePeriodicReportEngine.generateReport(
            trips: [trip],
            periodKey: RideReportPeriodKey(kind: .month, year: 2026, ordinal: 9),
            filter: RideHistoryFilter(),
            metadataByTripId: [:],
            maskFootprintStartEnd: true,
            referenceDate: day,
            timeZone: tz
        )
        let fpTrack = try! XCTUnwrap(report.footprint.tracks.first)
        XCTAssertEqual(fpTrack.segments.count, 2)
        for seg in fpTrack.segments {
            for i in 0..<(seg.count - 1) {
                let a = (seg[i].latitude, seg[i].longitude)
                let b = (seg[i + 1].latitude, seg[i + 1].longitude)
                XCTAssertGreaterThan(Self.independentSphericalMinDistanceMeters(center: startCenter, a: a, b: b), 300.0)
                XCTAssertGreaterThan(Self.independentPlanarLineMinDistanceMeters(center: startCenter, a: a, b: b), 300.0)
            }
        }
    }

    /// Round 7 Scenario 10 (REPORT-10):
    /// Exact 300.0m boundary (<=300m rejected in both single & periodic), adjacent inside/outside distances,
    /// ±180° antimeridian unwrapping (short path, never 360° globe wrap), and >60-point downsampling verified
    /// by BOTH independent spherical and independent planar canvas line verifiers.
    func testRound7_Scenario10_Exact300mBoundaryAntimeridianUnwrapAndDownsampledCanvasPaths() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let cal = RideReportPeriodKey.isoCalendar(timeZone: tz)
        let day = cal.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 10))!
        let ts = day.timeIntervalSince1970

        // 1. Exact 300.0m boundary at equator (lon=10.0, avoiding GPS Null Island 0,0 sentinel):
        //    dLon = (300.0 / 6_371_000.0) * 180 / pi
        let center = (0.0, 10.0)
        let exact300Deg = (300.0 / 6_371_000.0) * 180.0 / .pi
        let inside299_5Deg = (299.5 / 6_371_000.0) * 180.0 / .pi
        let outside300_5Deg = (300.5 / 6_371_000.0) * 180.0 / .pi

        let exactA = (-0.005, 10.0 + exact300Deg)
        let exactB = (0.005, 10.0 + exact300Deg)
        XCTAssertEqual(
            RideSharePrivacyHelper.pointToSegmentDistanceMeters(point: center, segStart: exactA, segEnd: exactB),
            300.0,
            accuracy: 1e-4
        )
        XCTAssertTrue(
            RideSharePrivacyHelper.segmentViolatesPrivacyCircle(segStart: exactA, segEnd: exactB, center: center, maskRadiusMeters: 300.0),
            "Exact 300.0m chord MUST be rejected (<= 300m)"
        )
        XCTAssertTrue(
            RideSharePrivacyHelper.segmentViolatesPrivacyCircle(segStart: (-0.005, 10.0 + inside299_5Deg), segEnd: (0.005, 10.0 + inside299_5Deg), center: center, maskRadiusMeters: 300.0)
        )
        XCTAssertFalse(
            RideSharePrivacyHelper.segmentViolatesPrivacyCircle(segStart: (-0.005, 10.0 + outside300_5Deg), segEnd: (0.005, 10.0 + outside300_5Deg), center: center, maskRadiusMeters: 300.0)
        )

        // Single-trip maskedSegments must ALSO reject exact 300.0m point and exact 300.0m chord
        let exactBoundaryPts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: ts,       latitude: 0.0,    longitude: 10.0,                 speedKmh: 20),
            TripTrackPoint(timestamp: ts + 10,  latitude: -0.008, longitude: 10.0 + exact300Deg,   speedKmh: 20),
            TripTrackPoint(timestamp: ts + 20,  latitude: -0.005, longitude: 10.0 + exact300Deg,   speedKmh: 20),
            TripTrackPoint(timestamp: ts + 30,  latitude: 0.005,  longitude: 10.0 + exact300Deg,   speedKmh: 20),
            TripTrackPoint(timestamp: ts + 40,  latitude: 0.008,  longitude: 10.0 + exact300Deg,   speedKmh: 20),
            TripTrackPoint(timestamp: ts + 50,  latitude: 0.020,  longitude: 10.0,                 speedKmh: 20)
        ]
        let exactSingleSegs = RideSharePrivacyHelper.maskedSegments(from: exactBoundaryPts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertEqual(exactSingleSegs.count, 2, "Single-trip maskedSegments must split exact 300.0m chord")

        // 2. ±180° antimeridian unwrapping keeps canvas span tiny (~0.002°), NEVER wrapping 360° across the globe
        let unwrapped = RideSharePrivacyHelper.unwrapSegmentsForPlanarCanvas([
            [(0.010, 179.999), (0.012, -179.999)]
        ])
        let lons = unwrapped.flatMap { $0.map(\.1) }
        XCTAssertLessThan((lons.max() ?? 0) - (lons.min() ?? 0), 0.01, "Antimeridian segment must unwrap to ~0.002°, not 359.998°")

        // 3. >60-point real downsampling at 85°N: verify final output chords against BOTH spherical and planar verifiers
        let cLat = 85.000
        let cLon = 10.000
        let mPerDegLat = 111_195.0
        let mPerDegLon85 = 111_195.0 * cos(cLat * .pi / 180.0)
        var densePts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: ts, latitude: cLat, longitude: cLon, speedKmh: 20)
        ]
        for i in 0..<120 {
            let theta = -.pi * 0.6 + (Double(i) / 119.0) * (.pi * 1.2)
            let lat = cLat + (315.0 * sin(theta)) / mPerDegLat
            let lon = cLon + (315.0 * cos(theta)) / mPerDegLon85
            densePts.append(TripTrackPoint(timestamp: ts + Double(i + 1) * 2.0, latitude: lat, longitude: lon, speedKmh: 20))
        }
        let endPt = (85.018, 10.000)
        densePts.append(TripTrackPoint(timestamp: ts + 300.0, latitude: endPt.0, longitude: endPt.1, speedKmh: 20))

        let dsTrip = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "ds-85n-planar", startedAt: ts, endedAt: ts + 300, distanceKm: 3.0, durationSec: 300,
                maxSpeedKmh: 25, avgSpeedKmh: 20, peakPowerWatts: 900, peakRegenWatts: 0,
                consumedWh: 60, regenWh: 0, avgWhPerKm: 20, maxCellDeltaMv: 10, maxCellTempC: 20, maxMosTempC: 25, archiveReason: "manual"
            ),
            trackPoints: densePts
        )
        let dsReport = RidePeriodicReportEngine.generateReport(
            trips: [dsTrip],
            periodKey: RideReportPeriodKey(kind: .month, year: 2026, ordinal: 9),
            filter: RideHistoryFilter(),
            metadataByTripId: [:],
            maskFootprintStartEnd: true,
            referenceDate: day,
            timeZone: tz
        )
        let dsTrack = try! XCTUnwrap(dsReport.footprint.tracks.first)
        let outCount = dsTrack.segments.reduce(0) { $0 + $1.count }
        XCTAssertLessThanOrEqual(outCount, 60)
        XCTAssertGreaterThanOrEqual(outCount, 2)
        for seg in dsTrack.segments {
            for i in 0..<(seg.count - 1) {
                let a = (seg[i].latitude, seg[i].longitude)
                let b = (seg[i + 1].latitude, seg[i + 1].longitude)
                XCTAssertGreaterThan(Self.independentSphericalMinDistanceMeters(center: (cLat, cLon), a: a, b: b), 300.0)
                XCTAssertGreaterThan(Self.independentPlanarLineMinDistanceMeters(center: (cLat, cLon), a: a, b: b), 300.0)
                XCTAssertGreaterThan(Self.independentPlanarLineMinDistanceMeters(center: endPt, a: a, b: b), 300.0)
            }
        }
    }

    // MARK: - Round 8 Mandatory Regression Scenarios 10–12 (REPORT-11)

    /// Round 8 Scenario 10 (REPORT-11):
    /// Antimeridian-crossing map snapshot region calculation (`179.999° -> -179.999°`, reverse direction,
    /// and multi-segment tracks straddling ±180°) MUST focus locally around ±180° instead of center=0°, span=320°.
    func testRound8_Scenario10_AntimeridianMapSnapshotRegionForwardReverseAndMultiSegment() {
        // 1. Mandatory counterexample: A=(10.000, 179.999), B=(10.001, -179.999)
        let forwardRegion = try! XCTUnwrap(RideSharePrivacyHelper.computeMapSnapshotRegion(for: [
            [(10.000, 179.999), (10.001, -179.999)]
        ]))
        XCTAssertEqual(forwardRegion.centerLatitude, 10.0005, accuracy: 1e-5)
        XCTAssertEqual(abs(forwardRegion.centerLongitude), 180.0, accuracy: 1e-4, "Center longitude must focus at ±180°, NOT 0°")
        XCTAssertLessThan(forwardRegion.longitudeDelta, 0.01, "Longitude span must be ~0.003°, NOT 320°")
        XCTAssertLessThan(forwardRegion.latitudeDelta, 0.01)

        // 2. Reverse antimeridian crossing: -179.999 -> 179.999
        let reverseRegion = try! XCTUnwrap(RideSharePrivacyHelper.computeMapSnapshotRegion(for: [
            [(10.001, -179.999), (10.000, 179.999)]
        ]))
        XCTAssertEqual(abs(reverseRegion.centerLongitude), 180.0, accuracy: 1e-4)
        XCTAssertLessThan(reverseRegion.longitudeDelta, 0.01)

        // 3. Multiple independent visible segments on opposite sides of ±180° (e.g. after privacy break)
        let multiSegRegion = try! XCTUnwrap(RideSharePrivacyHelper.computeMapSnapshotRegion(for: [
            [(10.000, 179.996), (10.002, 179.999)],
            [(10.004, -179.999), (10.006, -179.996)]
        ]))
        XCTAssertEqual(abs(multiSegRegion.centerLongitude), 180.0, accuracy: 1e-4, "Multi-segment ±180° center must remain at ±180°")
        XCTAssertLessThan(multiSegRegion.longitudeDelta, 0.02, "Multi-segment ±180° span must be local (~0.012°), not global")
    }

    /// Round 8 Scenario 11 (REPORT-11):
    /// Projected map backdrop validation detects cross-world anomalous long lines, invalid/off-canvas projections,
    /// and projected 2D edges cutting inside projected privacy circles, triggering safe fallback to masked vector canvas.
    func testRound8_Scenario11_MapProjectionAnomalousLongLineAndPrivacySafetyFallback() {
        let geoSegments: [[(Double, Double)]] = [
            [(10.000, 179.999), (10.001, -179.999)]
        ]
        // 1. Valid local projection on 320x180 canvas -> passes
        let validProj: [[(Double, Double)]] = [
            [(150.0, 95.0), (170.0, 85.0)]
        ]
        let safeCircle = RideSharePrivacyHelper.ProjectedPrivacyCircle(centerX: 60.0, centerY: 90.0, radiusPoints: 25.0)
        XCTAssertTrue(
            RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: geoSegments,
                projectedSegments: validProj,
                canvasWidth: 320.0,
                canvasHeight: 180.0,
                projectedPrivacyCircles: [safeCircle]
            )
        )

        // 2. Cross-world anomalous long line (short 0.002° geo edge stretched to 290pt > 75% of 320pt) -> MUST fail & fallback
        let crossWorldProj: [[(Double, Double)]] = [
            [(15.0, 90.0), (305.0, 90.0)]
        ]
        XCTAssertFalse(
            RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: geoSegments,
                projectedSegments: crossWorldProj,
                canvasWidth: 320.0,
                canvasHeight: 180.0,
                projectedPrivacyCircles: []
            ),
            "Cross-world anomalous long line must be rejected to trigger masked vector fallback"
        )

        // 3. Projected 2D edge cuts through projected start/end privacy circle -> MUST fail & fallback
        let encroachingCircle = RideSharePrivacyHelper.ProjectedPrivacyCircle(centerX: 160.0, centerY: 90.0, radiusPoints: 12.0)
        XCTAssertFalse(
            RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: geoSegments,
                projectedSegments: validProj,
                canvasWidth: 320.0,
                canvasHeight: 180.0,
                projectedPrivacyCircles: [encroachingCircle]
            ),
            "Projected map edge entering privacy circle must fail validation and fall back safely"
        )

        // 4. Non-finite or off-canvas projection -> MUST fail & fallback
        XCTAssertFalse(
            RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: geoSegments,
                projectedSegments: [[(Double.nan, 90.0), (170.0, 85.0)]],
                canvasWidth: 320.0,
                canvasHeight: 180.0,
                projectedPrivacyCircles: []
            )
        )
        XCTAssertFalse(
            RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: geoSegments,
                projectedSegments: [[(-500.0, -500.0), (-490.0, -490.0)]],
                canvasWidth: 320.0,
                canvasHeight: 180.0,
                projectedPrivacyCircles: []
            )
        )
    }

    /// Round 8 Scenario 12 (REPORT-11):
    /// Normal domestic coordinates, high-latitude (85°N) tracks, privacy toggle off, short trip completely hidden
    /// inside 300m privacy circle (must NEVER fall back to unmasked raw track), and planar canvas regression.
    func testRound8_Scenario12_NormalDomesticHighLatPrivacyToggleAndShortTripHidden() {
        let ts: TimeInterval = 1_776_230_000.0

        // 1. Normal domestic track (Shanghai ~31.23°N, 121.47°E)
        let shanghaiSegs: [[(Double, Double)]] = [
            [(31.230, 121.470), (31.240, 121.480)]
        ]
        let shRegion = try! XCTUnwrap(RideSharePrivacyHelper.computeMapSnapshotRegion(for: shanghaiSegs))
        XCTAssertEqual(shRegion.centerLatitude, 31.235, accuracy: 1e-4)
        XCTAssertEqual(shRegion.centerLongitude, 121.475, accuracy: 1e-4)
        XCTAssertEqual(shRegion.latitudeDelta, 0.0145, accuracy: 1e-4)
        XCTAssertEqual(shRegion.longitudeDelta, 0.0145, accuracy: 1e-4)

        // 2. High-latitude track (85°N) computes valid local map region without clamping failure
        let highLatRegion = try! XCTUnwrap(RideSharePrivacyHelper.computeMapSnapshotRegion(for: [
            [(85.005, 9.800), (85.010, 10.200)]
        ]))
        XCTAssertEqual(highLatRegion.centerLatitude, 85.0075, accuracy: 1e-4)
        XCTAssertEqual(highLatRegion.centerLongitude, 10.000, accuracy: 1e-4)

        // 3. Short trip completely inside 300m privacy circle -> maskedSegments empty, map region nil (no fallback to raw!)
        let shortPts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: ts, latitude: 31.2300, longitude: 121.4700, speedKmh: 15),
            TripTrackPoint(timestamp: ts + 20, latitude: 31.2308, longitude: 121.4705, speedKmh: 15),
            TripTrackPoint(timestamp: ts + 40, latitude: 31.2312, longitude: 121.4708, speedKmh: 15)
        ]
        let maskedShort = RideSharePrivacyHelper.maskedSegments(from: shortPts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertTrue(maskedShort.isEmpty, "Short trip inside 300m circle must remain completely hidden")
        XCTAssertNil(RideSharePrivacyHelper.computeMapSnapshotRegion(for: maskedShort))

        // 4. Privacy toggle OFF retains full unmasked track and valid map region
        let unmaskedShort = RideSharePrivacyHelper.maskedSegments(from: shortPts, maskStartEndRegion: false, maskRadiusMeters: 300.0)
        XCTAssertEqual(unmaskedShort.count, 1)
        XCTAssertEqual(unmaskedShort[0].count, 3)
        XCTAssertNotNil(RideSharePrivacyHelper.computeMapSnapshotRegion(for: unmaskedShort))
    }

    // MARK: - Round 9 Mandatory Regression Groups 7–8 (REPORT-12)

    /// Round 9 Group 7 (REPORT-12):
    /// Segments completely outside all four edges (left/right/top/bottom) and grazing outside corners
    /// of a 320x180 canvas — even when all endpoints stay within the ±25% anomaly tolerance —
    /// MUST be rejected so the poster automatically falls back to the masked vector canvas.
    func testRound9_Group07_CompletelyOutOfBoundsSegmentsOnAllFourEdgesRejected() {
        let geo: [[(Double, Double)]] = [
            [(31.2300, 121.4700), (31.2310, 121.4710)]
        ]
        let outOfBoundsCases: [(String, [[(Double, Double)]])] = [
            ("left-edge counterexample (-50,90)->(-30,100)", [[(-50.0, 90.0), (-30.0, 100.0)]]),
            ("right-edge (340,90)->(370,100)", [[(340.0, 90.0), (370.0, 100.0)]]),
            ("top-edge (140,-30)->(180,-10)", [[(140.0, -30.0), (180.0, -10.0)]]),
            ("bottom-edge (140,195)->(180,215)", [[(140.0, 195.0), (180.0, 215.0)]]),
            ("top-left outside diagonal (-40,10)->(10,-30)", [[(-40.0, 10.0), (10.0, -30.0)]]),
            ("bottom-right outside diagonal (310,200)->(350,170)", [[(310.0, 200.0), (350.0, 170.0)]])
        ]
        for (label, projected) in outOfBoundsCases {
            XCTAssertFalse(
                RideSharePrivacyHelper.validateProjectedMapSegments(
                    geoSegments: geo,
                    projectedSegments: projected,
                    canvasWidth: 320.0,
                    canvasHeight: 180.0,
                    projectedPrivacyCircles: []
                ),
                "Completely invisible segment (\(label)) must fail validation and trigger masked vector fallback"
            )
        }
    }

    /// Round 9 Group 8 (REPORT-12):
    /// Segments with BOTH endpoints outside `[0, 320] x [0, 180]` (within ±25% tolerance) that genuinely
    /// cross the visible canvas MUST be accepted; meanwhile privacy circle encroachment, antimeridian
    /// anomalous long lines, and normal domestic / high-latitude projections remain unaffected.
    func testRound9_Group08_CrossingSegmentWithBothEndpointsOutsideAcceptedAndNoRegression() {
        // Use a realistic ~0.05° span so crossing the 320x180 canvas is NOT flagged as an anomalous micro-geo long line
        let normalGeo: [[(Double, Double)]] = [
            [(31.2000, 121.4500), (31.2500, 121.5000)]
        ]

        // 1. Both endpoints outside canvas (within ±25% tolerance and <= 75% width local edge), genuinely crossing canvas -> MUST pass
        let crossingCases: [(String, [[(Double, Double)]])] = [
            ("vertical cross (160,-20)->(160,200)", [[(160.0, -20.0), (160.0, 200.0)]]),
            ("top-left diagonal corner cross (-20,40)->(40,-20)", [[(-20.0, 40.0), (40.0, -20.0)]]),
            ("bottom-right diagonal corner cross (280,200)->(340,140)", [[(280.0, 200.0), (340.0, 140.0)]]),
            ("exact canvas edge touch (0,40)->(0,120)", [[(0.0, 40.0), (0.0, 120.0)]])
        ]
        for (label, projected) in crossingCases {
            XCTAssertTrue(
                RideSharePrivacyHelper.validateProjectedMapSegments(
                    geoSegments: normalGeo,
                    projectedSegments: projected,
                    canvasWidth: 320.0,
                    canvasHeight: 180.0,
                    projectedPrivacyCircles: []
                ),
                "Segment crossing visible canvas (\(label)) must be accepted"
            )
        }

        // 2. Crossing segment that cuts through a projected 300m privacy circle MUST still be rejected
        let centerPrivacyCircle = RideSharePrivacyHelper.ProjectedPrivacyCircle(centerX: 160.0, centerY: 90.0, radiusPoints: 20.0)
        XCTAssertFalse(
            RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: normalGeo,
                projectedSegments: [[(160.0, -20.0), (160.0, 200.0)]],
                canvasWidth: 320.0,
                canvasHeight: 180.0,
                projectedPrivacyCircles: [centerPrivacyCircle]
            ),
            "Crossing segment entering projected privacy circle must still fail validation"
        )

        // 3. Antimeridian cross-world anomalous long line MUST still be rejected
        let microAntimeridianGeo: [[(Double, Double)]] = [
            [(10.000, 179.999), (10.001, -179.999)]
        ]
        XCTAssertFalse(
            RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: microAntimeridianGeo,
                projectedSegments: [[(10.0, 90.0), (310.0, 90.0)]],
                canvasWidth: 320.0,
                canvasHeight: 180.0,
                projectedPrivacyCircles: []
            )
        )

        // 4. Normal domestic and high-latitude visible segments continue to pass cleanly
        let highLatGeo: [[(Double, Double)]] = [
            [(85.005, 9.800), (85.010, 10.200)]
        ]
        XCTAssertTrue(
            RideSharePrivacyHelper.validateProjectedMapSegments(
                geoSegments: highLatGeo,
                projectedSegments: [[(80.0, 120.0), (240.0, 60.0)]],
                canvasWidth: 320.0,
                canvasHeight: 180.0,
                projectedPrivacyCircles: [RideSharePrivacyHelper.ProjectedPrivacyCircle(centerX: 20.0, centerY: 160.0, radiusPoints: 15.0)]
            )
        )
    }
}
