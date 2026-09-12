import HealthKit
import CoreGraphics
import SwiftData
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

    func testCompleteReportBuildsStructuredLocalDataForRequestedRange() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let markedCheckInID = UUID()
        let source = ReportSourceData(
            checkIns: [
                reportCheckIn(id: markedCheckInID, day: 5, mood: 2, note: "Hard workday", marked: true),
                reportCheckIn(day: 7, mood: 4),
                reportCheckIn(day: 12, mood: 5)
            ],
            symptoms: [
                reportSymptom(day: 5, name: "Headache", category: "Neurological / Sensory", severity: 2),
                reportSymptom(day: 5, name: "Headache", category: "Neurological / Sensory", severity: 3),
                reportSymptom(day: 7, name: "Headache", category: "Neurological / Sensory", severity: 1)
            ],
            events: [
                reportEvent(day: 6, title: "Dose Changed"),
                reportEvent(day: 12, title: "Outside Range")
            ]
        )

        let report = ReportDataEngine.generate(
            type: .complete, dateRange: range, source: source, calendar: calendar
        )

        XCTAssertEqual(report.type, .complete)
        XCTAssertEqual(report.dateRange, range)
        XCTAssertEqual(report.coverage.first { $0.id == "checkIns" }?.recordedDays, 2)
        XCTAssertEqual(report.coverage.first { $0.id == "checkIns" }?.expectedDays, 7)
        XCTAssertEqual(report.metrics.first { $0.id == "mood" }?.summary.mean, 3)
        XCTAssertEqual(report.symptoms.first?.daysReported, 2)
        XCTAssertEqual(report.symptoms.first?.severity.count, 3)
        XCTAssertEqual(report.notableEvents.map(\.title), ["Dose Changed"])
        XCTAssertEqual(report.patientMarkedObservations.map(\.text), ["Hard workday"])
        XCTAssertTrue(report.healthKitSummaries.isEmpty)
    }

    func testReportTypesSelectRelevantStatisticsAndAuthorizedHealthData() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let source = ReportSourceData(
            checkIns: [reportCheckIn(day: 5, mood: 3)],
            symptoms: [
                reportSymptom(day: 5, name: "Memory Difficulty", category: "Cognitive", severity: 2),
                reportSymptom(day: 5, name: "Nausea", category: "General Physical", severity: 1)
            ],
            events: []
        )
        let health = HealthKitSnapshot(
            startDate: range.start,
            endDate: range.end,
            metrics: [
                HealthMetricSummary(id: "sleep", section: "Sleep", label: "Time Asleep", value: "7 hr"),
                HealthMetricSummary(id: "mood", section: "Mental Health", label: "State of Mind", value: "2 entries"),
                HealthMetricSummary(id: "steps", section: "Activity", label: "Steps", value: "5,000"),
                HealthMetricSummary(id: "empty", section: "Activity", label: "No Value", value: nil)
            ]
        )

        let psychiatry = ReportDataEngine.generate(
            type: .psychiatry,
            dateRange: range,
            source: source,
            authorizedHealthKitSnapshot: health,
            calendar: calendar
        )
        let primaryCare = ReportDataEngine.generate(
            type: .primaryCare,
            dateRange: range,
            source: source,
            authorizedHealthKitSnapshot: health,
            calendar: calendar
        )

        XCTAssertNotNil(psychiatry.metrics.first { $0.id == "mood" })
        XCTAssertEqual(psychiatry.symptoms.map(\.name), ["Memory Difficulty"])
        XCTAssertEqual(psychiatry.healthKitSummaries.map(\.id), ["sleep", "mood"])
        XCTAssertEqual(primaryCare.metrics.map(\.id), ["functioning"])
        XCTAssertEqual(Set(primaryCare.symptoms.map(\.name)), Set(["Memory Difficulty", "Nausea"]))
        XCTAssertEqual(primaryCare.healthKitSummaries.map(\.id), ["sleep", "mood", "steps"])
    }

    func testReportOmitsHealthKitWhenSnapshotIsAbsentOrDoesNotCoverRange() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let partialSnapshot = HealthKitSnapshot(
            startDate: date(year: 2026, month: 9, day: 6),
            endDate: range.end,
            metrics: [HealthMetricSummary(id: "steps", section: "Activity", label: "Steps", value: "5,000")]
        )
        let emptySource = ReportSourceData(checkIns: [], symptoms: [], events: [])

        XCTAssertTrue(ReportDataEngine.generate(
            type: .complete, dateRange: range, source: emptySource, calendar: calendar
        ).healthKitSummaries.isEmpty)
        XCTAssertTrue(ReportDataEngine.generate(
            type: .complete,
            dateRange: range,
            source: emptySource,
            authorizedHealthKitSnapshot: partialSnapshot,
            calendar: calendar
        ).healthKitSummaries.isEmpty)
    }

    @MainActor
    func testPDFExporterPaginatesLongReport() throws {
        let items = (1...160).map {
            ReportPDFItem(
                title: "Observation \($0)",
                detail: "A deliberately repeated report detail that must wrap and continue without being cut off."
            )
        }
        let document = ReportPDFDocument(
            title: "Pagination Test",
            dateRange: "Sep 1, 2026 - Sep 30, 2026",
            sections: [ReportPDFSection(title: "Detailed Appendix", items: items)]
        )

        let url = try ReportPDFExporter.generate(document)
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = CGPDFDocument(url as CFURL)

        XCTAssertNotNil(pdf)
        XCTAssertGreaterThan(pdf?.numberOfPages ?? 0, 1)
        XCTAssertEqual(pdf?.page(at: 1)?.getBoxRect(.mediaBox).width, 612)
        XCTAssertEqual(pdf?.page(at: 1)?.getBoxRect(.mediaBox).height, 792)
    }

    @MainActor
    func testEncryptedBackupRestoresOriginalDevelopmentState() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: DailyCheckIn.self,
            SymptomDefinition.self,
            DailySymptomObservation.self,
            SymptomEpisode.self,
            SymptomChange.self,
            Medication.self,
            MedicationDosePeriod.self,
            MedicationEvent.self,
            JournalEvent.self,
            PatientReportMarker.self,
            configurations: configuration
        )
        let context = container.mainContext
        let checkIn = DailyCheckIn(entryDate: date(year: 2026, month: 9, day: 10), notes: "Backed-up note")
        checkIn.mood = 4
        let symptom = SymptomDefinition(name: "Test Symptom", category: "General Physical", isBuiltIn: false, sortOrder: 0)
        let medication = Medication(name: "Development Medication")
        context.insert(checkIn)
        context.insert(symptom)
        context.insert(medication)
        context.insert(DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: symptom.id, severity: 2))
        context.insert(MedicationEvent(medicationID: medication.id, eventType: "lateDose", timestamp: checkIn.entryDate))
        context.insert(PatientReportMarker(recordType: "dailyCheckIn", recordID: checkIn.id))
        try context.save()

        let original = try BackupService.capture(from: context)
        let encrypted = try BackupService.encryptedData(for: original, password: "development-password")
        let validated = try BackupService.decryptAndValidate(encrypted, password: "development-password")
        XCTAssertEqual(validated.metadata.recordCount, original.metadata.recordCount)

        let later = DailyCheckIn(entryDate: date(year: 2026, month: 9, day: 11), notes: "Not in backup")
        checkIn.notes = "Changed after backup"
        context.insert(later)
        try context.save()

        try BackupService.restore(validated, into: context)
        let restored = try context.fetch(FetchDescriptor<DailyCheckIn>())
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.id, checkIn.id)
        XCTAssertEqual(restored.first?.notes, "Backed-up note")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailySymptomObservation>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MedicationEvent>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PatientReportMarker>()), 1)
    }

    @MainActor
    func testEncryptedBackupRejectsWrongPasswordAndTampering() throws {
        let backup = HealthJournalBackup(
            format: HealthJournalBackup.format,
            metadata: BackupMetadata(createdAt: .now, schemaVersion: HealthJournalBackup.schemaVersion,
                appVersion: "Test", recordCount: 0),
            checkIns: [], symptomDefinitions: [], observations: [], episodes: [], changes: [],
            medications: [], dosePeriods: [], medicationEvents: [], journalEvents: [], reportMarkers: []
        )
        let encrypted = try BackupService.encryptedData(for: backup, password: "correct-password")

        XCTAssertThrowsError(try BackupService.decryptAndValidate(encrypted, password: "wrong-password"))
        var altered = encrypted
        altered[altered.index(before: altered.endIndex)] ^= 1
        XCTAssertThrowsError(try BackupService.decryptAndValidate(altered, password: "correct-password"))
    }

    private func reportCheckIn(
        id: UUID = UUID(),
        day: Int,
        mood: Int? = nil,
        note: String? = nil,
        marked: Bool = false
    ) -> ReportSourceData.CheckIn {
        ReportSourceData.CheckIn(
            id: id,
            date: date(year: 2026, month: 9, day: day),
            mood: mood,
            anxiety: 2,
            energy: 3,
            irritability: 1,
            motivation: 3,
            functionalImpact: 2,
            mentalEffortTolerance: 2,
            notes: note,
            isMarkedForReport: marked
        )
    }

    private func reportSymptom(
        day: Int,
        name: String,
        category: String,
        severity: Int
    ) -> ReportSourceData.Symptom {
        ReportSourceData.Symptom(
            id: UUID(),
            date: date(year: 2026, month: 9, day: day),
            name: name,
            category: category,
            severity: severity,
            note: nil,
            isMarkedForReport: false
        )
    }

    private func reportEvent(day: Int, title: String) -> ReportSourceData.Event {
        ReportSourceData.Event(
            id: UUID(),
            date: date(year: 2026, month: 9, day: day),
            category: "Medication",
            title: title,
            detail: nil,
            isMarkedForReport: false
        )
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
