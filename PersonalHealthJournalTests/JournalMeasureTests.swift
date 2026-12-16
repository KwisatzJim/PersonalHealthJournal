import HealthKit
import XCTest
@testable import PersonalHealthJournal

final class JournalMeasureTests: XCTestCase {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "America/Chicago")!
        return result
    }

    private func date(_ day: Int) -> Date {
        calendar.date(from: .init(year: 2026, month: 11, day: day))!
    }

    @MainActor
    func testLocalMeasureQuestionsUseNamedFieldsAndCompletedPeriods() throws {
        for (question, target) in [
            ("Has my sleep improved?", JournalMeasure.sleep),
            ("How has my mood changed?", .mood),
            ("Has my energy changed?", .energy),
            ("Has my mental effort changed?", .mentalEffort),
            ("How has my functional impact changed?", .functionalImpact)
        ] {
            let plan = try XCTUnwrap(JournalQuestionParser.parse(
                question, definitions: [], today: date(9), calendar: calendar
            ), question)
            XCTAssertEqual(plan.intent, .measureChange(target))
            let range = try XCTUnwrap(plan.range)
            XCTAssertEqual(range.end, date(9))
            XCTAssertEqual(calendar.dateComponents([.day], from: range.start, to: range.end).day, 30)
        }
    }

    @MainActor
    func testSleepAnswerUsesDatedEvidenceForEachExactPeriod() async {
        let range = StatisticsDateRange(start: date(4), end: date(6))
        let answer = await SleepQuestionAnswer.load(range: range, now: date(7), calendar: calendar) { period in
            if period == range {
                return HealthComparisonSeries(values: [self.date(4): 450, self.date(5): 510, self.date(6): 300], limited: false)
            }
            return HealthComparisonSeries(values: [self.date(2): 420, self.date(3): 420], limited: false)
        }
        XCTAssertTrue(answer.summary.contains("60 min longer"))
        XCTAssertEqual(answer.findings.map { $0.evidence.map(\.date) }, [[date(5), date(4)], [date(3), date(2)]])
    }

    @MainActor
    func testSleepAnswerPreservesUnavailableAndLimitedHistory() async {
        let range = StatisticsDateRange(start: date(4), end: date(6))
        let answer = await SleepQuestionAnswer.load(range: range, now: date(7), calendar: calendar) { period in
            guard period == range else { throw HealthComparisonError.unavailable }
            return HealthComparisonSeries(values: [self.date(4): 360], limited: true)
        }
        XCTAssertFalse(answer.summary.contains("longer"))
        XCTAssertTrue(answer.findings.first?.detail.contains("Limited history") == true)
        XCTAssertTrue(answer.findings.last?.detail.contains("unavailable") == true)
        XCTAssertEqual(answer.findings.flatMap(\.evidence).count, 1)
    }

    @MainActor
    func testFirstDizzinessQuestionFindsOnlyDatedLogs() throws {
        let dizziness = SymptomDefinition(name: "Dizziness / Vertigo", category: "Neurological / Sensory", isBuiltIn: true, sortOrder: 0)
        let plan = try XCTUnwrap(JournalQuestionParser.parse(
            "When did I first start experiencing dizziness?", definitions: [dizziness], today: date(9), calendar: calendar
        ))
        XCTAssertEqual(plan.intent, .first)
        let checkIn = DailyCheckIn(entryDate: date(1), notes: "Private note")
        let observation = DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: dizziness.id, severity: 2)
        let result = JournalAnswer.calculate(
            plan: plan, definitions: [dizziness], checkIns: [checkIn], observations: [observation],
            episodes: [], changes: [], today: date(9), calendar: calendar
        )
        XCTAssertEqual(result.findings.flatMap(\.evidence).map(\.date), [date(1)])
        XCTAssertTrue(result.findings.flatMap(\.evidence).compactMap(\.notes).isEmpty)
    }

    @MainActor
    func testLifetimeCountsIncludeOlderEvidenceWithoutChangingTheDefault() throws {
        let symptom = SymptomDefinition(name: "Headache", category: "Neurological / Sensory", isBuiltIn: true, sortOrder: 0)
        let earlier = DailyCheckIn(entryDate: calendar.date(byAdding: .day, value: -40, to: date(9))!)
        let rating = DailySymptomObservation(checkInID: earlier.id, symptomDefinitionID: symptom.id, severity: 1)
        for question in ["How many times have I ever logged headaches?", "How often did I log headaches in all time?"] {
            let plan = try XCTUnwrap(JournalQuestionParser.parse(question, definitions: [symptom], today: date(9), calendar: calendar))
            XCTAssertNil(plan.range)
            let answer = JournalAnswer.calculate(
                plan: plan, definitions: [symptom], checkIns: [earlier], observations: [rating], episodes: [],
                changes: [], today: date(9), calendar: calendar
            )
            XCTAssertEqual(answer.findings.flatMap(\.evidence).map(\.date), [earlier.entryDate])
        }
        let question = "How often did I log headaches?"
        let normal = try XCTUnwrap(JournalQuestionParser.parse(question, definitions: [symptom], today: date(9), calendar: calendar))
        XCTAssertEqual(normal.range, .thirtyDays(endingOn: date(9), calendar: calendar))
    }

    @MainActor
    func testFrequencyChangeIsNeverTreatedAsSeverityChange() {
        let symptom = SymptomDefinition(name: "Headache", category: "Neurological / Sensory", isBuiltIn: true, sortOrder: 0)
        XCTAssertNil(JournalQuestionParser.parse("When did I log the most headaches?", definitions: [symptom]))
        XCTAssertEqual(JournalQuestionParser.parse("When was my most recent headache?", definitions: [symptom])?.intent, .last)
        for question in ["Has how often I log headaches changed?", "How often have headaches changed after a dose change?"] {
            XCTAssertNil(JournalQuestionParser.parse(question, definitions: [symptom]))
        }
    }

    @MainActor
    func testActivityAverageIncludesOnlyRecordedDailyTotals() {
        let totals: [Date: Double] = [date(3): 6200, date(4): 0, date(6): 3100]
        XCTAssertEqual(HealthKitService.averageDailyTotals(totals), 3100)
        XCTAssertNil(HealthKitService.averageDailyTotals([:]))
    }

    @MainActor
    func testDiscreteSeriesUsesEachReadingCompletionDayAndRespectsHistoryCutoff() {
        let type = HKQuantityType(.restingHeartRate)
        let unit = HKUnit.count().unitDivided(by: .minute())
        let firstDay = date(4)
        let secondDay = date(5)
        let end = date(7)
        let single = HKQuantitySample(
            type: type, quantity: HKQuantity(unit: unit, doubleValue: 55), start: secondDay, end: secondDay
        )
        let expanded: [HealthComparisonSeries.QuantityReading] = [
            .init(quantity: HKQuantity(unit: unit, doubleValue: 100),
                  interval: DateInterval(start: firstDay.addingTimeInterval(-600), end: firstDay)),
            .init(quantity: HKQuantity(unit: unit, doubleValue: 72),
                  interval: DateInterval(start: firstDay, duration: 60)),
            .init(quantity: HKQuantity(unit: unit, doubleValue: 61),
                  interval: DateInterval(start: secondDay.addingTimeInterval(-60), end: secondDay)),
            .init(quantity: HKQuantity(unit: unit, doubleValue: 75),
                  interval: DateInterval(start: end, duration: 0))
        ]
        let result = HealthComparisonSeries.dailyAverages(
            samples: [single], seriesReadings: expanded, metric: .restingHeartRate,
            in: .init(start: firstDay, end: end), earliest: firstDay, calendar: calendar
        )
        XCTAssertEqual(result, [firstDay: 72, secondDay: 58])
        let week = WeeklyHealth.summarize(
            sleep: nil, restingHeartRate: result.map { .init(date: $0.key, beatsPerMinute: $0.value) },
            sleepLimited: false, restingHeartRateLimited: false, calendar: calendar
        )
        XCTAssertEqual(week.metrics.first?.days.map(\.date), [firstDay, secondDay])
    }

    @MainActor
    func testTimelineUsesBothValuesFromLatestAuthorizedBloodPressureReading() {
        let start = date(4)
        let end = date(5)
        let morning = start.addingTimeInterval(9 * 3600)
        let afternoon = start.addingTimeInterval(15 * 3600)
        let unit = HKUnit.millimeterOfMercury()
        func reading(at date: Date, systolic: Double, diastolic: Double) -> HKCorrelation {
            let top = HKQuantitySample(
                type: HKQuantityType(.bloodPressureSystolic),
                quantity: HKQuantity(unit: unit, doubleValue: systolic), start: date, end: date
            )
            let bottom = HKQuantitySample(
                type: HKQuantityType(.bloodPressureDiastolic),
                quantity: HKQuantity(unit: unit, doubleValue: diastolic), start: date, end: date
            )
            return HKCorrelation(type: HKCorrelationType(.bloodPressure), start: date, end: date, objects: [top, bottom])
        }
        let readings = [
            reading(at: morning, systolic: 120, diastolic: 80),
            reading(at: end, systolic: 150, diastolic: 90),
            reading(at: afternoon, systolic: 135, diastolic: 85)
        ]
        let result = HealthKitService.latestBloodPressure(in: .init(start: morning, end: end), readings: readings)
        XCTAssertEqual(result?.timestamp, afternoon)
        let precision = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
        XCTAssertEqual(result?.detail, "\(135.0.formatted(precision))/\(85.0.formatted(precision)) mmHg")
        XCTAssertNil(HealthKitService.latestBloodPressure(
            in: .init(start: afternoon.addingTimeInterval(1), end: end), readings: readings
        ))
    }
}
