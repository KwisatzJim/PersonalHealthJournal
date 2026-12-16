import Foundation
import SwiftData
import XCTest
@testable import PersonalHealthJournal

final class JournalAnswerTests: XCTestCase {
    @MainActor
    func testFirstAndLastAnswerFromRecordedDaysWithEverySameDaySource() throws {
        let fixture = try Fixture()
        let headache = fixture.symptom("Headache")
        let dizziness = fixture.symptom("Dizziness")
        let initial = fixture.log(headache, daysAgo: 140, hour: 7, severity: 1, notes: "Headache after reading")
        let initialDayRating = fixture.checkIn(headache, daysAgo: 140, severity: 2, notes: "Private check-in notes")
        let latestMorning = fixture.log(headache, daysAgo: 2, hour: 8, severity: 3)
        let latestEvening = fixture.log(headache, daysAgo: 2, hour: 20, severity: 1)
        _ = fixture.checkIn(headache, daysAgo: 1, severity: 0)
        _ = fixture.log(dizziness, daysAgo: 150, hour: 9, severity: 3)
        _ = fixture.log(dizziness, daysAgo: 0, hour: 9, severity: 2)

        let first = try fixture.answer(.first, symptom: headache)
        XCTAssertEqual(first.findings.map(\.title), ["Headache"])
        let firstEvidence = first.findings.flatMap(\.evidence)
        XCTAssertEqual(Set(firstEvidence.map(\.id)), ["log-\(initial.id)", "daily-\(initialDayRating.id)"])
        XCTAssertEqual(Set(firstEvidence.map { fixture.calendar.startOfDay(for: $0.date) }), [fixture.date(daysAgo: 140)])
        XCTAssertTrue(firstEvidence.contains { $0.notes == "Headache after reading" })
        XCTAssertFalse(firstEvidence.contains { $0.notes?.contains("Private check-in") == true })

        let last = try fixture.answer(.last, symptom: headache)
        XCTAssertEqual(Set(last.findings.flatMap(\.evidence).map(\.id)), [
            "log-\(latestMorning.id)",
            "log-\(latestEvening.id)"
        ])
    }

    @MainActor
    func testDateAnswerRetainsAllDatedEvidenceAndUsesTheLegacyUpdateDate() throws {
        let fixture = try Fixture()
        let symptom = fixture.symptom("Light Sensitivity")
        let episodes = (2...25).map {
            fixture.log(symptom, daysAgo: $0 * 3, hour: 14, severity: 2)
        }
        let endDate = fixture.date(daysAgo: 98, hour: 9)
        let legacy = SymptomEpisode(
            symptomDefinitionID: symptom.id,
            startDate: fixture.date(daysAgo: 100, hour: 9),
            endDate: endDate
        )
        let update = fixture.addLegacyUpdate(legacy, daysAgo: 99, hour: 15, severity: 3, note: "Light from window")
        _ = fixture.checkIn(symptom, daysAgo: 0, severity: 0)
        _ = fixture.checkIn(fixture.symptom("Dizziness"), daysAgo: 0, severity: 3)
        let result = try fixture.answer(.dates, symptom: symptom)

        let sources = result.findings.flatMap(\.evidence)
        let expectedIDs = Set(episodes.map { "log-\($0.id)" }).union(["log-\(legacy.id)", "update-\(update.id)"])
        XCTAssertEqual(Set(sources.map(\.id)), expectedIDs)
        XCTAssertEqual(sources.count, expectedIDs.count)
        let supportingUpdate = try XCTUnwrap(sources.first { $0.id == "update-\(update.id)" })
        XCTAssertEqual(supportingUpdate.date, fixture.date(daysAgo: 99, hour: 15))
        XCTAssertEqual(supportingUpdate.notes, "Light from window")
        XCTAssertFalse(sources.contains { fixture.calendar.isDate($0.date, inSameDayAs: endDate) })
    }

    @MainActor
    func testCountUsesDistinctDaysAndRetainsRepeatedEntriesWithinRequestedRange() throws {
        let fixture = try Fixture()
        let symptom = fixture.symptom("Dizziness")
        let first = fixture.log(symptom, daysAgo: 8, hour: 0, severity: 2)
        let second = fixture.log(symptom, daysAgo: 8, hour: 16, severity: 1)
        let rating = fixture.checkIn(symptom, daysAgo: 6, severity: 3)
        _ = fixture.checkIn(symptom, daysAgo: 7, severity: 0)
        _ = fixture.log(symptom, daysAgo: 9, hour: 20, severity: 2)
        _ = fixture.log(symptom, daysAgo: 5, hour: 0, severity: 2)

        let answer = try fixture.answer(.count, symptom: symptom, range: fixture.range(from: 8, until: 5))
        let evidence = answer.findings.flatMap(\.evidence)
        XCTAssertEqual(Set(evidence.map(\.id)), ["log-\(first.id)", "log-\(second.id)", "daily-\(rating.id)"])
        XCTAssertEqual(Set(evidence.map { fixture.calendar.startOfDay(for: $0.date) }).count, 2)
        XCTAssertEqual(evidence.count, 3)
        let detail = try XCTUnwrap(answer.findings.first?.detail)
        XCTAssertTrue(detail.contains("2 days recorded"))
        XCTAssertTrue(detail.contains("3 entries"))
    }

    @MainActor
    func testFrequencyRanksByRecordedDaysAndLeavesOutZeroOnlySymptoms() throws {
        let fixture = try Fixture()
        let sameDay = fixture.symptom("Headache")
        let moreDays = fixture.symptom("Dizziness")
        let zeroOnly = fixture.symptom("Nausea")
        for hour in [8, 12, 20] {
            _ = fixture.log(sameDay, daysAgo: 2, hour: hour, severity: 1)
        }
        for offset in [1, 3] {
            _ = fixture.checkIn(moreDays, daysAgo: offset, severity: 1)
        }
        _ = fixture.checkIn(zeroOnly, daysAgo: 1, severity: 0)

        let result = try fixture.answer(.frequent, range: fixture.range(from: 4, until: 0))
        XCTAssertEqual(result.findings.first?.title, "Dizziness")
        XCTAssertFalse(result.findings.contains { $0.title == "Nausea" })
    }

    @MainActor
    func testChangeUsesDailyPeakAndExplicitZeroWithTwoCompletedPeriods() throws {
        let fixture = try Fixture()
        let symptom = fixture.symptom("Headache")
        _ = fixture.checkIn(symptom, daysAgo: 4, severity: 1)
        _ = fixture.checkIn(symptom, daysAgo: 3, severity: 3)
        let zero = fixture.checkIn(symptom, daysAgo: 2, severity: 0)
        _ = fixture.log(symptom, daysAgo: 1, hour: 8, severity: 2)
        _ = fixture.log(symptom, daysAgo: 1, hour: 20, severity: 1)
        _ = fixture.checkIn(symptom, daysAgo: 0, severity: 3)
        let result = try fixture.answer(.change, symptom: symptom, range: fixture.range(from: 2, until: 0))
        let finding = try XCTUnwrap(result.findings.first)

        XCTAssertTrue(finding.evidence.contains { $0.id == "daily-\(zero.id)" })
        XCTAssertEqual(Set(finding.evidence.map { fixture.calendar.startOfDay(for: $0.date) }), [
            fixture.date(daysAgo: 4), fixture.date(daysAgo: 3),
            fixture.date(daysAgo: 2), fixture.date(daysAgo: 1)
        ])
        let one = 1.0.formatted(.number.precision(.fractionLength(1)))
        let two = 2.0.formatted(.number.precision(.fractionLength(1)))
        XCTAssertTrue(finding.detail.contains("Before · \(two)/3 average daily peak · 2 of 2"))
        XCTAssertTrue(finding.detail.contains("After · \(one)/3 average daily peak · 2 of 2"))
        XCTAssertTrue(finding.detail.contains("Down \(one)"))
    }

    @MainActor
    func testSparseChangePreservesCoverageWithoutFillingUnratedDays() throws {
        let fixture = try Fixture()
        let symptom = fixture.symptom("Headache")
        let recent = fixture.checkIn(symptom, daysAgo: 1, severity: 0)
        let earlier = fixture.checkIn(symptom, daysAgo: 3, severity: 3)
        let result = try fixture.answer(.change, symptom: symptom, range: fixture.range(from: 2, until: 0))
        let finding = try XCTUnwrap(result.findings.first)
        XCTAssertEqual(Set(finding.evidence.map(\.id)), ["daily-\(recent.id)", "daily-\(earlier.id)"])
        XCTAssertTrue(finding.detail.contains("1 of 2"))
        XCTAssertTrue(finding.detail.contains("A change needs ratings for every day in both periods."))
    }

    @MainActor
    func testMoodChangeUsesLatestDailyMoodWithoutIncludingUnrelatedRatingsOrNotes() throws {
        let fixture = try Fixture()
        let old = fixture.dailyCheckIn(daysAgo: 2, hour: 9)
        old.mood = 2
        let morning = fixture.dailyCheckIn(daysAgo: 1, hour: 9)
        morning.mood = 1
        let afternoon = fixture.dailyCheckIn(daysAgo: 1, hour: 14, notes: "Private check-in notes")
        afternoon.mood = 4
        let evening = fixture.dailyCheckIn(daysAgo: 1, hour: 21)
        evening.energy = 5
        _ = fixture.log(fixture.symptom("Headache"), daysAgo: 1, hour: 12, severity: 3)

        let result = try fixture.answer(.measureChange(.mood), range: fixture.range(from: 1, until: 0))
        XCTAssertEqual(result.findings.map(\.title), ["Mood"])
        let evidence = result.findings.flatMap(\.evidence)
        XCTAssertEqual(evidence.map(\.id), ["checkin-\(old.id)-mood", "checkin-\(afternoon.id)-mood"])
        XCTAssertTrue(evidence.allSatisfy { $0.notes == nil })
        XCTAssertTrue(evidence.last?.detail.contains("4/5") == true)
    }

    @MainActor
    func testSelectedMedicationChangeUsesEqualCompletedWindowsExcludingEventDateAndToday() throws {
        let fixture = try Fixture()
        let symptom = fixture.symptom("Headache")
        let days = [6, 5, 4, 3, 2, 1, 0]
        let ratings = days.map { fixture.checkIn(symptom, daysAgo: $0, severity: 1) }
        let medicationID = UUID()
        let change = MedicationEvent(
            medicationID: medicationID,
            eventType: MedicationEventType.doseChanged.rawValue,
            timestamp: fixture.date(daysAgo: 3, hour: 11),
            notes: "Private medication note"
        )
        let result = try fixture.answer(.medicationChange, symptom: symptom, anchor: change)
        let sources = result.findings.flatMap(\.evidence)
        // The anchor is shown separately from the ratings used for the averages.
        XCTAssertTrue(result.period.contains(MedicationEventType.doseChanged.label))
        XCTAssertTrue(result.period.contains(change.timestamp.formatted(Date.FormatStyle(
            date: .abbreviated, time: .shortened, calendar: fixture.calendar, timeZone: fixture.calendar.timeZone
        ))))
        let expectedIDs = Set([1, 2, 4, 5].map { "daily-\(ratings[$0].id)" })
        XCTAssertEqual(Set(sources.map(\.id)), expectedIDs)
        XCTAssertFalse((result.summary + result.findings.map(\.detail).joined()).contains("Private medication note"))
        XCTAssertTrue((result.summary + result.findings.map(\.detail).joined()).contains("caused"))

        let missed = MedicationEvent(
            medicationID: medicationID,
            eventType: MedicationEventType.missedDose.rawValue,
            timestamp: change.timestamp
        )
        XCTAssertTrue(try fixture.answer(.medicationChange, symptom: symptom, anchor: missed).findings.isEmpty)
        XCTAssertTrue(try fixture.answer(.medicationChange, symptom: symptom).findings.isEmpty)
    }

    @MainActor
    private final class Fixture {
        private let container: ModelContainer
        let calendar: Calendar
        let today: Date
        private var definitions: [SymptomDefinition] = []
        private var checkIns: [DailyCheckIn] = []
        private var observations: [DailySymptomObservation] = []
        private var episodes: [SymptomEpisode] = []
        private var legacyChanges: [SymptomChange] = []

        init() throws {
            container = try ModelContainer(
                for: DailyCheckIn.self, SymptomDefinition.self, DailySymptomObservation.self,
                SymptomEpisode.self, SymptomChange.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
            self.calendar = calendar
            today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12)))
        }

        func date(daysAgo: Int, hour: Int = 0) -> Date {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: today)!
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        }

        func range(from startDaysAgo: Int, until endDaysAgo: Int) -> StatisticsDateRange {
            StatisticsDateRange(start: date(daysAgo: startDaysAgo), end: date(daysAgo: endDaysAgo))
        }

        func symptom(_ name: String) -> SymptomDefinition {
            let symptom = SymptomDefinition(name: name, category: "Custom", isBuiltIn: false, sortOrder: definitions.count)
            definitions.append(symptom)
            return symptom
        }

        func checkIn(
            _ symptom: SymptomDefinition, daysAgo: Int, severity: Int, notes: String? = nil
        ) -> DailySymptomObservation {
            let checkIn = dailyCheckIn(daysAgo: daysAgo, hour: 13, notes: notes)
            let observation = DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: symptom.id, severity: severity)
            observations.append(observation)
            return observation
        }

        func dailyCheckIn(daysAgo: Int, hour: Int, notes: String? = nil) -> DailyCheckIn {
            let checkIn = DailyCheckIn(entryDate: date(daysAgo: daysAgo, hour: hour), notes: notes)
            checkIns.append(checkIn)
            return checkIn
        }

        func log(
            _ symptom: SymptomDefinition, daysAgo: Int, hour: Int, severity: Int, notes: String? = nil
        ) -> SymptomEpisode {
            let episode = SymptomEntryPersistence.create(
                in: container.mainContext, symptomID: symptom.id, timestamp: date(daysAgo: daysAgo, hour: hour),
                severity: severity, notes: notes
            )
            episodes.append(episode)
            return episode
        }

        func addLegacyUpdate(
            _ episode: SymptomEpisode, daysAgo: Int, hour: Int, severity: Int, note: String
        ) -> SymptomChange {
            episodes.append(episode)
            let update = SymptomChange(
                episodeID: episode.id, timestamp: date(daysAgo: daysAgo, hour: hour), severity: severity, note: note
            )
            legacyChanges.append(update)
            return update
        }

        func answer(
            _ intent: JournalQuestionIntent,
            symptom: SymptomDefinition? = nil,
            range: StatisticsDateRange? = nil,
            anchor: MedicationEvent? = nil
        ) throws -> JournalAnswer {
            let changes = try container.mainContext.fetch(FetchDescriptor<SymptomChange>())
            return JournalAnswer.calculate(
                plan: JournalQuestionPlan(intent: intent, symptomID: symptom?.id, range: range),
                definitions: definitions, checkIns: checkIns, observations: observations,
                episodes: episodes, changes: changes + legacyChanges, anchor: anchor, today: today, calendar: calendar
            )
        }
    }
}
