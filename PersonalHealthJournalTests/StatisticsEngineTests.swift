import HealthKit
import XCTest
@testable import PersonalHealthJournal

final class StatisticsEngineTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testNumericSummaryForOddAndEvenDatasets() {
        let odd = StatisticsEngine.summary(of: [1, 2, 9])
        XCTAssertEqual(odd.count, 3)
        XCTAssertEqual(odd.mean, 4)
        XCTAssertEqual(odd.median, 2)
        XCTAssertEqual(odd.minimum, 1)
        XCTAssertEqual(odd.maximum, 9)
        XCTAssertEqual(odd.range, 8)

        let even = StatisticsEngine.summary(of: [1, 2, 3, 10])
        XCTAssertEqual(even.mean, 4)
        XCTAssertEqual(even.median, 2.5)
    }

    func testEmptySummaryHasNoInventedValues() {
        let result = StatisticsEngine.summary(of: [Int]())
        XCTAssertEqual(result.count, 0)
        XCTAssertNil(result.mean)
        XCTAssertNil(result.median)
        XCTAssertNil(result.minimum)
        XCTAssertNil(result.maximum)
        XCTAssertNil(result.range)
    }

    func testFrequencyAndSeverityDistribution() {
        XCTAssertEqual(
            StatisticsEngine.frequency(of: ["Headache", "Fatigue", "Headache"]),
            ["Headache": 2, "Fatigue": 1]
        )
        XCTAssertEqual(
            StatisticsEngine.severityDistribution([1, 2, 2, 3, 3, 3]),
            [1: 1, 2: 2, 3: 3]
        )
    }

    func testStandardDateRangesAndPreviousPeriod() {
        let endingDate = date(year: 2026, month: 9, day: 11)
        let range = StatisticsDateRange.sevenDays(endingOn: endingDate, calendar: calendar)

        XCTAssertEqual(range.start, date(year: 2026, month: 9, day: 5))
        XCTAssertEqual(range.end, date(year: 2026, month: 9, day: 12))
        XCTAssertEqual(range.previousPeriod.end, range.start)
        XCTAssertEqual(range.previousPeriod.start, date(year: 2026, month: 8, day: 29))
        XCTAssertEqual(
            StatisticsDateRange.thirtyDays(endingOn: endingDate, calendar: calendar)
                .end.timeIntervalSince(
                    StatisticsDateRange.thirtyDays(endingOn: endingDate, calendar: calendar).start
                ),
            30 * 86_400
        )
        XCTAssertEqual(
            StatisticsDateRange.ninetyDays(endingOn: endingDate, calendar: calendar)
                .end.timeIntervalSince(
                    StatisticsDateRange.ninetyDays(endingOn: endingDate, calendar: calendar).start
                ),
            90 * 86_400
        )
    }

    func testSymptomDayCountDeduplicatesSameDayAndExcludesOutsideRange() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11),
            calendar: calendar
        )
        let timestamps = [
            date(year: 2026, month: 9, day: 5, hour: 8),
            date(year: 2026, month: 9, day: 5, hour: 18),
            date(year: 2026, month: 9, day: 7),
            date(year: 2026, month: 9, day: 12)
        ]

        XCTAssertEqual(
            StatisticsEngine.symptomDayCount(
                timestamps: timestamps,
                in: range,
                calendar: calendar
            ),
            2
        )
    }

    func testEpisodeDurationAndPeakSeverity() {
        let start = date(year: 2026, month: 9, day: 10, hour: 8)
        let end = date(year: 2026, month: 9, day: 10, hour: 11)

        XCTAssertEqual(StatisticsEngine.episodeDuration(start: start, end: end), 10_800)
        XCTAssertEqual(StatisticsEngine.episodeDuration(start: end, end: start), 0)
        XCTAssertEqual(StatisticsEngine.peakSeverity([1, 3, 2]), 3)
        XCTAssertNil(StatisticsEngine.peakSeverity([Int]()))
    }

    func testPeriodOverPeriodChange() {
        let result = StatisticsEngine.comparePeriods(
            current: [3, 5],
            previous: [2, 2]
        )

        XCTAssertEqual(result.currentMean, 4)
        XCTAssertEqual(result.previousMean, 2)
        XCTAssertEqual(result.absoluteChange, 2)
        XCTAssertEqual(result.percentChange, 1)

        XCTAssertNil(
            StatisticsEngine.comparePeriods(current: [1], previous: [0]).percentChange
        )
    }

    func testDataCompletenessCountsUniqueRecordedDays() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11),
            calendar: calendar
        )
        let result = StatisticsEngine.dataCompleteness(
            recordedDates: [
                date(year: 2026, month: 9, day: 5),
                date(year: 2026, month: 9, day: 5, hour: 12),
                date(year: 2026, month: 9, day: 8)
            ],
            in: range,
            calendar: calendar
        )

        XCTAssertEqual(result.recordedDays, 2)
        XCTAssertEqual(result.expectedDays, 7)
        XCTAssertEqual(result.fraction, 2.0 / 7.0, accuracy: 0.000_001)
    }

    func testGroupedSummariesKeepSampleSizesVisible() {
        let result = StatisticsEngine.groupedSummaries([
            PairedMeasurement(value: 2, group: 0),
            PairedMeasurement(value: 4, group: 1),
            PairedMeasurement(value: 2, group: 1)
        ])

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0], GroupedSummary(
            group: 0,
            summary: NumericSummary(count: 1, mean: 2, median: 2, minimum: 2, maximum: 2)
        ))
        XCTAssertEqual(result[1].group, 1)
        XCTAssertEqual(result[1].summary.count, 2)
        XCTAssertEqual(result[1].summary.mean, 3)
    }

    @MainActor
    func testHealthKitSymptomSeverityMappingRejectsUnknownValues() {
        XCTAssertEqual(
            HealthKitService.symptomSeverityValue(for: 1),
            HKCategoryValueSeverity.mild.rawValue
        )
        XCTAssertEqual(
            HealthKitService.symptomSeverityValue(for: 2),
            HKCategoryValueSeverity.moderate.rawValue
        )
        XCTAssertEqual(
            HealthKitService.symptomSeverityValue(for: 3),
            HKCategoryValueSeverity.severe.rawValue
        )
        XCTAssertNil(HealthKitService.symptomSeverityValue(for: 0))
        XCTAssertNil(HealthKitService.symptomSeverityValue(for: 4))
    }

    func testHealthKitSymptomMappingsUseExactBuiltInAllowlist() {
        let expected: [(String, HKCategoryTypeIdentifier)] = [
            ("Headache", .headache),
            ("Dizziness / Vertigo", .dizziness),
            ("Fatigue", .fatigue),
            ("Nausea", .nausea)
        ]

        for (localName, identifier) in expected {
            XCTAssertEqual(
                HealthKitSymptomMapping.mapping(
                    forLocalName: localName,
                    isBuiltIn: true
                )?.identifier,
                identifier
            )
        }

        XCTAssertNil(HealthKitSymptomMapping.mapping(forLocalName: "headache", isBuiltIn: true))
        XCTAssertNil(HealthKitSymptomMapping.mapping(forLocalName: "Severe Nausea", isBuiltIn: true))
        XCTAssertNil(HealthKitSymptomMapping.mapping(forLocalName: "Headache", isBuiltIn: false))
    }

    @MainActor
    func testOverallMoodMapsExplicitlyToStateOfMindValence() {
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 1), -1)
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 2), -0.5)
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 3), 0)
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 4), 0.5)
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 5), 1)
        XCTAssertNil(HealthKitService.stateOfMindValence(for: 0))
        XCTAssertNil(HealthKitService.stateOfMindValence(for: 6))
    }

    private func date(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 0
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour
        ))!
    }
}
