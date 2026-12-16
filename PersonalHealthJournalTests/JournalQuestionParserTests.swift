import Foundation
import XCTest
@testable import PersonalHealthJournal

final class JournalQuestionParserTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }

    private var today: Date { date(2026, 11, 4, hour: 14) }

    @MainActor
    func testCustomSymptomCannotSilentlyReplaceMeasure() throws {
        let sleep = definition("Sleep")
        XCTAssertNil(parse("Has my sleep improved?", [sleep]))
        XCTAssertNil(parse("Has my mood changed?", [definition("Mood")]))
        XCTAssertNil(parse("Has my sleep improved after a dose change?", [sleep]))
        let duration = try XCTUnwrap(parse("Has my sleep duration improved?", [sleep]))
        XCTAssertEqual(duration.intent, .measureChange(.sleep))
        XCTAssertNil(duration.symptomID)
        XCTAssertEqual(parse("When did I first log sleep?", [sleep])?.symptomID, sleep.id)
    }

    @MainActor
    func testFirstAndLastQuestionsResolveNamedSymptomsAcrossTheJournal() throws {
        let dizziness = definition("Dizziness / Vertigo")
        let headache = definition("Headache")

        let first = try XCTUnwrap(parse("When did I first log dizziness?", [dizziness, headache]))
        XCTAssertEqual(first.intent, .first)
        XCTAssertEqual(first.symptomID, dizziness.id)
        XCTAssertNil(first.range)

        let last = try XCTUnwrap(parse("When was my last headache?", [dizziness, headache]))
        XCTAssertEqual(last.intent, .last)
        XCTAssertEqual(last.symptomID, headache.id)
        XCTAssertNil(last.range)
    }

    @MainActor
    func testNamedDateQuestionUsesAliasAndIncludesFourteenLocalDates() throws {
        let brainFog = definition("Mental Fatigue / Brain Fog")
        let plan = try XCTUnwrap(parse("Which days did I log brain fog in the last two weeks?", [brainFog]))

        XCTAssertEqual(plan.intent, .dates)
        XCTAssertEqual(plan.symptomID, brainFog.id)
        XCTAssertEqual(plan.range, StatisticsDateRange(start: date(2026, 10, 22), end: date(2026, 11, 5)))
    }

    @MainActor
    func testCountMatchesPluralAndUsesThePreviousCalendarMonth() throws {
        let headache = definition("Headache")
        let plan = try XCTUnwrap(parse("How often did I log headaches last month?", [headache]))

        XCTAssertEqual(plan.intent, .count)
        XCTAssertEqual(plan.symptomID, headache.id)
        XCTAssertEqual(plan.range, StatisticsDateRange(start: date(2026, 10, 1), end: date(2026, 11, 1)))
    }

    @MainActor
    func testMostFrequentSymptomsDoesNotRequireAnIndividualSymptom() throws {
        let plan = try XCTUnwrap(parse("Which symptoms did I record most frequently last month?", []))

        XCTAssertEqual(plan.intent, .frequent)
        XCTAssertNil(plan.symptomID)
        XCTAssertEqual(plan.range, StatisticsDateRange(start: date(2026, 10, 1), end: date(2026, 11, 1)))
    }

    @MainActor
    func testNamedAndGeneralChangeQuestionsUseTheRequestedPeriodOrDefault() throws {
        let headache = definition("Headache")
        let named = try XCTUnwrap(parse("How have my headaches changed over the past three months?", [headache]))

        XCTAssertEqual(named.intent, .change)
        XCTAssertEqual(named.symptomID, headache.id)
        XCTAssertEqual(named.range, StatisticsDateRange(start: date(2026, 8, 4), end: date(2026, 11, 4)))

        let general = try XCTUnwrap(parse("Which symptoms are improving?", [headache]))
        XCTAssertEqual(general.intent, .change)
        XCTAssertNil(general.symptomID)
        XCTAssertEqual(general.range, StatisticsDateRange(start: date(2026, 10, 5), end: date(2026, 11, 4)))
    }

    @MainActor
    func testCustomSymptomMatchesTodayAndYesterdayWithoutConsumingAdjacentDays() throws {
        let symptom = definition("Ear Pressure", category: "Custom")

        let todayPlan = try XCTUnwrap(parse("Which days did I log ear pressure today?", [symptom]))
        XCTAssertEqual(todayPlan.intent, .dates)
        XCTAssertEqual(todayPlan.symptomID, symptom.id)
        XCTAssertEqual(todayPlan.range, StatisticsDateRange(start: date(2026, 11, 4), end: date(2026, 11, 5)))

        let yesterday = try XCTUnwrap(parse("How often did I log ear pressure yesterday?", [symptom]))
        XCTAssertEqual(yesterday.intent, .count)
        XCTAssertEqual(yesterday.symptomID, symptom.id)
        XCTAssertEqual(yesterday.range, StatisticsDateRange(start: date(2026, 11, 3), end: date(2026, 11, 4)))
    }

    @MainActor
    func testAmbiguousNamesAndPartialWordCollisionsFallThrough() {
        let first = definition("Headache")
        let duplicate = definition("Headache", category: "Custom")
        let ache = definition("Ache", category: "Custom")

        XCTAssertNil(parse("When was my last headache?", [first, duplicate]))
        XCTAssertNil(parse("When was my last stomachache?", [ache]))
        XCTAssertNil(parse("Which days did I log headaches and dizziness?", [first, definition("Dizziness / Vertigo")]))
    }

    @MainActor
    func testExplicitISODatesIncludeBothEndsAcrossSpringDaylightSaving() throws {
        let headache = definition("Headache")
        let singleDay = try XCTUnwrap(parse("Which days did I log headaches on 2026-03-08?", [headache]))
        XCTAssertEqual(singleDay.range, StatisticsDateRange(start: date(2026, 3, 8), end: date(2026, 3, 9)))
        XCTAssertEqual(singleDay.range?.end.timeIntervalSince(date(2026, 3, 8)), 23 * 3_600)

        let span = try XCTUnwrap(parse("How often did I log headaches between 2026-03-07 and 2026-03-09?", [headache]))
        XCTAssertEqual(span.range, StatisticsDateRange(start: date(2026, 3, 7), end: date(2026, 3, 10)))
    }

    @MainActor
    func testUnsupportedDateConstraintsDoNotBecomeAnImplicitDefaultRange() {
        let headache = definition("Headache")

        XCTAssertNil(parse("How often did I log headaches last summer?", [headache]))
        XCTAssertNil(parse("Which days did I log headaches since my last appointment?", [headache]))
        XCTAssertNil(parse("How often did I log headaches in the past 0 days?", [headache]))
        XCTAssertNil(parse("Which days did I log headaches on 2026-02-30?", [headache]))
        XCTAssertNil(parse("Which days did I log headaches on 2026-11-05?", [headache]))
        XCTAssertNil(parse("How often did I log headaches last month on Mondays?", [headache]))
    }

    @MainActor
    func testDoseChangeQuestionsUseTheSelectedEventWorkflow() throws {
        let headache = definition("Headache")
        let general = try XCTUnwrap(parse("What changed after a dose change?", [headache]))

        XCTAssertEqual(general.intent, .medicationChange)
        XCTAssertNil(general.symptomID)
        XCTAssertNil(general.range)

        let named = try XCTUnwrap(parse("How did headaches change after a dosage change?", [headache]))
        XCTAssertEqual(named.intent, .medicationChange)
        XCTAssertEqual(named.symptomID, headache.id)
        XCTAssertNil(named.range)
    }

    @MainActor
    func testCausalAndTreatmentQuestionsAreNotJournalQueries() {
        let headache = definition("Headache")

        XCTAssertNil(parse("Did a dose change cause my headache?", [headache]))
        XCTAssertNil(parse("How often should I take medication for headaches?", [headache]))
        XCTAssertNil(parse("What changed after poor sleep?", [headache]))
    }

    @MainActor
    private func parse(_ question: String, _ definitions: [SymptomDefinition]) -> JournalQuestionPlan? {
        JournalQuestionParser.parse(question, definitions: definitions, today: today, calendar: calendar)
    }

    @MainActor
    private func definition(_ name: String, category: String = "Neurological / Sensory") -> SymptomDefinition {
        SymptomDefinition(name: name, category: category, isBuiltIn: false, sortOrder: 0)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
}
