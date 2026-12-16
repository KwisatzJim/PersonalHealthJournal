import Foundation

enum ReportType: String, CaseIterable, Identifiable {
    case psychiatry
    case primaryCare
    case complete
    case lifeEvents

    var id: Self { self }

    var title: String {
        switch self {
        case .psychiatry: "Psychiatry Report"
        case .primaryCare: "Primary Care Report"
        case .complete: "Complete Report"
        case .lifeEvents: "Life Events Report"
        }
    }
}

extension StatisticsDateRange {
    static func allHistory(
        checkIns: [DailyCheckIn] = [],
        symptomEpisodes: [SymptomEpisode] = [],
        medicationEvents: [MedicationEvent] = [],
        journalEvents: [JournalEvent],
        lifeEventsOnly: Bool = false,
        endingOn today: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Self {
        // Daily symptom ratings use their check-in date. Empty journals start today.
        var earliest = today
        for event in journalEvents where !JournalEventCategory.isDedicatedRecord(event.category) {
            if lifeEventsOnly && event.category == JournalEventCategory.originalHistoricalNote { continue }
            earliest = min(earliest, event.timestamp)
        }
        if !lifeEventsOnly {
            for checkIn in checkIns { earliest = min(earliest, checkIn.entryDate) }
            for episode in symptomEpisodes { earliest = min(earliest, episode.startDate) }
            for event in medicationEvents { earliest = min(earliest, event.timestamp) }
        }
        return Self(
            start: calendar.startOfDay(for: earliest),
            end: Self.lastDays(1, endingOn: today, calendar: calendar).end
        )
    }
}

struct ReportCoverage: Equatable, Identifiable {
    let id: String
    let label: String
    let recordedDays: Int
    let expectedDays: Int
}

struct ReportMetric: Equatable, Identifiable {
    let id: String
    let label: String
    let summary: NumericSummary
}

struct ReportSymptomStatistic: Equatable, Identifiable {
    let id: String
    let name: String
    let category: String
    let daysReported: Int
    let severity: NumericSummary
}

struct ReportEvent: Equatable, Identifiable {
    let id: UUID
    let date: Date
    let category: String
    let title: String
    let detail: String?
    var impact: Int? = nil
}

struct ReportObservation: Equatable, Identifiable {
    let id: String
    let date: Date
    let source: String
    let text: String
}

struct ReportHealthSummary: Equatable, Identifiable {
    let id: String
    let section: String
    let label: String
    let value: String
}

struct ReportData: Equatable {
    let type: ReportType
    let dateRange: StatisticsDateRange
    let coverage: [ReportCoverage]
    let metrics: [ReportMetric]
    let symptoms: [ReportSymptomStatistic]
    let notableEvents: [ReportEvent]
    let patientMarkedObservations: [ReportObservation]
    let healthKitSummaries: [ReportHealthSummary]
}

struct ReportSourceData {
    struct CheckIn {
        let id: UUID
        let date: Date
        let mood: Int?
        let anxiety: Int?
        let energy: Int?
        let irritability: Int?
        let motivation: Int?
        let functionalImpact: Int?
        let mentalEffortTolerance: Int?
        let notes: String?
        let isMarkedForReport: Bool
    }

    struct Symptom {
        let id: UUID
        let date: Date
        let name: String
        let category: String
        let severity: Int
        let note: String?
        let isMarkedForReport: Bool
    }

    struct Event {
        let id: UUID
        let date: Date
        let category: String
        let title: String
        let detail: String?
        let isMarkedForReport: Bool
        var impact: Int? = nil
        var isOriginalNote = false
    }

    let checkIns: [CheckIn]
    let symptoms: [Symptom]
    let events: [Event]

    init(checkIns: [CheckIn], symptoms: [Symptom], events: [Event]) {
        self.checkIns = checkIns
        self.symptoms = symptoms
        self.events = events
    }

    init(
        checkIns: [DailyCheckIn],
        symptomDefinitions: [SymptomDefinition],
        dailySymptoms: [DailySymptomObservation],
        symptomEpisodes: [SymptomEpisode],
        symptomChanges: [SymptomChange],
        medications: [Medication],
        medicationEvents: [MedicationEvent],
        journalEvents: [JournalEvent],
        reportMarkers: [PatientReportMarker]
    ) {
        let definitionsByID = Dictionary(uniqueKeysWithValues: symptomDefinitions.map { ($0.id, $0) })
        let checkInsByID = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0) })
        let medicationsByID = Dictionary(uniqueKeysWithValues: medications.map { ($0.id, $0) })
        let markerKeys = Set(reportMarkers.map { "\($0.recordType)-\($0.recordID)" })

        self.checkIns = checkIns.map {
            CheckIn(
                id: $0.id,
                date: $0.entryDate,
                mood: $0.mood,
                anxiety: $0.anxiety,
                energy: $0.energy,
                irritability: $0.irritability,
                motivation: $0.motivation,
                functionalImpact: $0.functionalImpact,
                mentalEffortTolerance: $0.mentalEffortTolerance,
                notes: $0.notes,
                isMarkedForReport: markerKeys.contains("dailyCheckIn-\($0.id)")
            )
        }

        var symptomItems = dailySymptoms.compactMap { observation -> Symptom? in
            guard let checkIn = checkInsByID[observation.checkInID],
                  let definition = definitionsByID[observation.symptomDefinitionID] else { return nil }
            return Symptom(
                id: observation.id,
                date: checkIn.entryDate,
                name: definition.name,
                category: definition.category,
                severity: observation.severity,
                note: nil,
                isMarkedForReport: false
            )
        }
        symptomItems += symptomEpisodes.compactMap { episode -> Symptom? in
            guard let definition = definitionsByID[episode.symptomDefinitionID] else { return nil }
            let severities = symptomChanges
                .filter { $0.episodeID == episode.id }
                .map(\.severity)
            guard let severity = StatisticsEngine.peakSeverity(severities) else { return nil }
            return Symptom(
                id: episode.id,
                date: episode.startDate,
                name: definition.name,
                category: definition.category,
                severity: severity,
                note: episode.notes,
                isMarkedForReport: episode.patientMarkedForReport
            )
        }
        symptoms = symptomItems

        var eventItems = Self.journalItems(journalEvents)
        eventItems += medicationEvents.map {
            let medicationName = medicationsByID[$0.medicationID]?.name ?? "Medication"
            return Event(
                id: $0.id,
                date: $0.timestamp,
                category: "Medication",
                title: "\(medicationName): \(Self.medicationEventLabel($0.eventType))",
                detail: $0.notes,
                isMarkedForReport: markerKeys.contains("medicationEvent-\($0.id)")
            )
        }
        events = eventItems
    }

    init(journalEvents: [JournalEvent]) {
        self.init(checkIns: [], symptoms: [], events: Self.journalItems(journalEvents))
    }

    private static func journalItems(_ journalEvents: [JournalEvent]) -> [Event] {
        journalEvents.filter { !JournalEventCategory.isDedicatedRecord($0.category) }.map {
            Event(
                id: $0.id,
                date: $0.timestamp,
                category: "Life Event",
                title: JournalEventCategory.label(for: $0.category),
                detail: $0.notes,
                isMarkedForReport: $0.patientMarkedForReport,
                impact: $0.impact,
                isOriginalNote: $0.category == JournalEventCategory.originalHistoricalNote
            )
        }
    }

    private static func medicationEventLabel(_ rawValue: String) -> String {
        switch rawValue {
        case "missedDose": "Missed Dose"
        case "lateDose": "Dose Taken Late"
        case "prnDose": "PRN / As-Needed Dose"
        case "medicationStarted": "Medication Started"
        case "medicationStopped": "Medication Stopped"
        case "doseChanged": "Dose Changed"
        case "suspectedSideEffect": "Suspected Side Effect"
        default: "Medication Event"
        }
    }
}

enum ReportDataEngine {
    static func generate(
        type: ReportType,
        dateRange: StatisticsDateRange,
        source: ReportSourceData,
        authorizedHealthKitSnapshot: HealthKitSnapshot? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) -> ReportData {
        if type == .lifeEvents {
            // Original historical notes share the journal event table with logged events.
            let events = source.events
                .filter { $0.category == "Life Event" && !$0.isOriginalNote && dateRange.contains($0.date) }
                .sorted { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date < $1.date }
                .map { ReportEvent(id: $0.id, date: $0.date, category: $0.category,
                                   title: $0.title, detail: $0.detail, impact: $0.impact) }
            return ReportData(
                type: type, dateRange: dateRange, coverage: [], metrics: [], symptoms: [],
                notableEvents: events, patientMarkedObservations: [], healthKitSummaries: []
            )
        }

        let checkIns = source.checkIns.filter { dateRange.contains($0.date) }
        let symptoms = source.symptoms.filter { dateRange.contains($0.date) }
        let events = source.events.filter { dateRange.contains($0.date) }

        return ReportData(
            type: type,
            dateRange: dateRange,
            coverage: coverage(
                checkIns: checkIns,
                symptoms: symptoms,
                range: dateRange,
                calendar: calendar
            ),
            metrics: metrics(for: type, checkIns: checkIns),
            symptoms: type == .psychiatry
                ? symptomStatistics(symptoms.filter { $0.category == "Cognitive" }, calendar: calendar)
                : symptomStatistics(symptoms, calendar: calendar),
            notableEvents: events
                .map { ReportEvent(id: $0.id, date: $0.date, category: $0.category, title: $0.title, detail: $0.detail) }
                .sorted { $0.date < $1.date },
            patientMarkedObservations: markedObservations(
                checkIns: checkIns,
                symptoms: symptoms,
                events: events
            ),
            healthKitSummaries: healthSummaries(
                for: type,
                snapshot: authorizedHealthKitSnapshot,
                range: dateRange
            )
        )
    }

    private static func coverage(
        checkIns: [ReportSourceData.CheckIn],
        symptoms: [ReportSourceData.Symptom],
        range: StatisticsDateRange,
        calendar: Calendar
    ) -> [ReportCoverage] {
        let expectedDays = StatisticsEngine.dataCompleteness(
            recordedDates: [], in: range, calendar: calendar
        ).expectedDays

        func item(id: String, label: String, dates: [Date]) -> ReportCoverage {
            ReportCoverage(
                id: id,
                label: label,
                recordedDays: StatisticsEngine.symptomDayCount(
                    timestamps: dates, in: range, calendar: calendar
                ),
                expectedDays: expectedDays
            )
        }

        return [
            item(id: "checkIns", label: "Daily Check-Ins", dates: checkIns.map(\.date)),
            item(id: "mood", label: "Overall Mood", dates: checkIns.filter { $0.mood != nil }.map(\.date)),
            item(id: "symptoms", label: "Symptoms", dates: symptoms.map(\.date))
        ]
    }

    private static func metrics(
        for type: ReportType,
        checkIns: [ReportSourceData.CheckIn]
    ) -> [ReportMetric] {
        var values: [(String, String, [Int])] = []
        if type != .primaryCare {
            values += [
                ("mood", "Overall Mood", checkIns.compactMap(\.mood)),
                ("anxiety", "Anxiety", checkIns.compactMap(\.anxiety)),
                ("energy", "Energy", checkIns.compactMap(\.energy)),
                ("irritability", "Irritability", checkIns.compactMap(\.irritability)),
                ("motivation", "Motivation", checkIns.compactMap(\.motivation)),
                ("mentalEffort", "Mental-Effort Tolerance", checkIns.compactMap(\.mentalEffortTolerance))
            ]
        }
        values.append(("functioning", "Functional Impact", checkIns.compactMap(\.functionalImpact)))

        return values.map {
            ReportMetric(id: $0.0, label: $0.1, summary: StatisticsEngine.summary(of: $0.2))
        }
    }

    private static func symptomStatistics(
        _ symptoms: [ReportSourceData.Symptom],
        calendar: Calendar
    ) -> [ReportSymptomStatistic] {
        let grouped = Dictionary(grouping: symptoms, by: { $0.name })
        let summaries: [ReportSymptomStatistic] = grouped.map { name, records in
            let reportedDays = Set(records.map { calendar.startOfDay(for: $0.date) }).count
            let severity = StatisticsEngine.summary(of: records.map(\.severity))
            let category = records.first?.category ?? "Other"
            return ReportSymptomStatistic(
                id: name,
                name: name,
                category: category,
                daysReported: reportedDays,
                severity: severity
            )
        }
        return summaries.sorted {
            $0.daysReported == $1.daysReported
                ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                : $0.daysReported > $1.daysReported
        }
    }

    private static func markedObservations(
        checkIns: [ReportSourceData.CheckIn],
        symptoms: [ReportSourceData.Symptom],
        events: [ReportSourceData.Event]
    ) -> [ReportObservation] {
        var result = checkIns.compactMap { checkIn -> ReportObservation? in
            guard checkIn.isMarkedForReport, let note = meaningful(checkIn.notes) else { return nil }
            return ReportObservation(id: "checkIn-\(checkIn.id)", date: checkIn.date, source: "Daily Check-In", text: note)
        }
        result += symptoms.compactMap { symptom -> ReportObservation? in
            guard symptom.isMarkedForReport, let note = meaningful(symptom.note) else { return nil }
            return ReportObservation(id: "symptom-\(symptom.id)", date: symptom.date, source: symptom.name, text: note)
        }
        result += events.compactMap { event -> ReportObservation? in
            guard event.isMarkedForReport, let detail = meaningful(event.detail) else { return nil }
            return ReportObservation(id: "event-\(event.id)", date: event.date, source: event.title, text: detail)
        }
        return result.sorted { $0.date < $1.date }
    }

    private static func meaningful(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func healthSummaries(
        for type: ReportType,
        snapshot: HealthKitSnapshot?,
        range: StatisticsDateRange
    ) -> [ReportHealthSummary] {
        guard let snapshot,
              snapshot.startDate == range.start,
              snapshot.endDate == range.end else { return [] }

        return snapshot.metrics.compactMap { metric in
            guard let value = metric.value else { return nil }
            if type == .psychiatry && metric.section != "Mental Health" && metric.section != "Sleep" {
                return nil
            }
            return ReportHealthSummary(
                id: metric.id,
                section: metric.section,
                label: metric.label,
                value: value
            )
        }
    }
}

// A chronological report keeps individual ratings instead of using the peak
// severity that the summary reports calculate for an entire episode.
struct SymptomReportEntry: Identifiable {
    enum Source: Int { case log, update, checkIn }

    let id: String
    let date: Date
    let name: String
    let severity: Int?
    let notes: String?
    let source: Source

    var timestampText: String {
        switch source {
        case .log: date.formatted(date: .abbreviated, time: .shortened)
        case .update: "\(date.formatted(date: .abbreviated, time: .shortened)) · Update"
        case .checkIn: "\(date.formatted(date: .abbreviated, time: .omitted)) · Daily Check-In"
        }
    }

    var severityText: String {
        switch severity {
        case 1: "Mild"
        case 2: "Moderate"
        case 3: "Severe"
        default: "Not recorded"
        }
    }

    static func entries(
        definitions: [SymptomDefinition],
        episodes: [SymptomEpisode],
        changes: [SymptomChange],
        checkIns: [DailyCheckIn],
        observations: [DailySymptomObservation]
    ) -> [Self] {
        let names = Dictionary(uniqueKeysWithValues: definitions.map { ($0.id, $0.name) })
        let dates = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0.entryDate) })
        let grouped = Dictionary(grouping: changes, by: \.episodeID)
        var result: [Self] = []
        for episode in episodes {
            let ratings = grouped[episode.id] ?? []
            let initial = episode.initialRating(in: ratings)
            let name = names[episode.symptomDefinitionID] ?? "Archived Symptom"
            var notes = [episode.notes].compactMap { $0 }
            if let note = initial?.note, note != episode.notes { notes.append(note) }
            result.append(Self(
                id: "log-\(episode.id)", date: episode.startDate, name: name,
                severity: initial?.severity, notes: notes.isEmpty ? nil : notes.joined(separator: "\n"),
                source: .log
            ))
            for change in ratings where change.id != initial?.id {
                result.append(Self(
                    id: "update-\(change.id)", date: change.timestamp, name: name,
                    severity: change.severity, notes: change.note, source: .update
                ))
            }
        }
        for observation in observations where observation.severity > 0 {
            guard let date = dates[observation.checkInID] else { continue }
            result.append(Self(
                id: "daily-\(observation.id)", date: date,
                name: names[observation.symptomDefinitionID] ?? "Archived Symptom",
                severity: observation.severity, notes: nil, source: .checkIn
            ))
        }
        return result.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            if $0.source != $1.source { return $0.source.rawValue < $1.source.rawValue }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.id < $1.id
        }
    }
}
