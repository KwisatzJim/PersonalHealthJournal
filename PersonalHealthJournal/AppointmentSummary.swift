import Foundation

struct AppointmentSummary {
    enum Category: String, CaseIterable, Identifiable {
        case questions, symptoms, function, medications, events, health

        var id: Self { self }

        var title: String {
            switch self {
            case .questions: "Questions to Discuss"
            case .symptoms: "Symptoms"
            case .function: "Daily Function"
            case .medications: "Medication Changes"
            case .events: "Life Events"
            case .health: "Apple Health"
            }
        }
    }

    struct Item: Identifiable {
        let id: String
        let category: Category
        let title: String
        let detail: String?
    }

    let items: [Item]
    let range: StatisticsDateRange
    let comparisonRange: StatisticsDateRange
    private let dateRangeText: String

    /// Includes the date of the visit and today, in the same calendar as the journal.
    static func range(
        since visit: Date, today: Date = .now, calendar: Calendar = .autoupdatingCurrent
    ) -> StatisticsDateRange {
        let start = calendar.startOfDay(for: min(visit, today))
        let todayStart = calendar.startOfDay(for: today)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart)!
        return StatisticsDateRange(start: start, end: calendar.startOfDay(for: tomorrow))
    }

    init(
        range: StatisticsDateRange,
        definitions: [SymptomDefinition],
        checkIns: [DailyCheckIn],
        observations: [DailySymptomObservation],
        episodes: [SymptomEpisode],
        changes: [SymptomChange],
        medications: [Medication],
        medicationEvents: [MedicationEvent],
        dosePeriods: [MedicationDosePeriod] = [],
        events: [JournalEvent],
        health: HealthKitSnapshot?,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.range = range
        dateRangeText = Self.dateRangeText(range, calendar: calendar)

        let days = max(range.dayCount(calendar: calendar), 1)
        let periods = RecoveryPeriods(days: days, endingBefore: range.end, calendar: calendar)
        comparisonRange = periods.previous
        let recovery = RecoveryDashboard(
            periods: periods, definitions: definitions, checkIns: checkIns, observations: observations,
            episodes: episodes, changes: changes, medicationEvents: medicationEvents, calendar: calendar
        )

        var items = Self.questionItems(events)
        let firstPositive = Self.firstPositiveDates(
            checkIns: checkIns, observations: observations, episodes: episodes, changes: changes
        )
        for symptom in recovery.symptoms {
            var detail = Self.comparisonText(
                symptom.series, scale: 3, periods: periods, calendar: calendar, symptom: true
            )
            if let first = firstPositive[symptom.id], range.contains(first) {
                detail += "\nFirst positive rating in the journal: " + Self.dateText(first, calendar: calendar)
            }
            items.append(Item(id: "symptom-\(symptom.id)", category: .symptoms, title: symptom.name, detail: detail))
        }

        let measures = [
            (id: "impact", title: "Impact on normal activities", scale: 4, series: recovery.functionalImpact),
            (id: "mental-effort", title: "Mental effort difficulty", scale: 3, series: recovery.mentalEffort),
            (id: "mood", title: "Mood", scale: 5, series: recovery.mood),
            (id: "anxiety", title: "Anxiety", scale: 3, series: recovery.anxiety),
            (id: "energy", title: "Energy", scale: 5, series: recovery.energy)
        ]
        for measure in measures where !measure.series.current.isEmpty || !measure.series.previous.isEmpty {
            items.append(Item(
                id: "function-\(measure.id)", category: .function, title: measure.title,
                detail: Self.comparisonText(measure.series, scale: measure.scale, periods: periods, calendar: calendar)
            ))
        }

        items += Self.medicationItems(recovery.medicationChanges, dosePeriods: dosePeriods, medications: medications,
                                     range: range, calendar: calendar)
        items += Self.lifeEventItems(events, range: range, calendar: calendar)
        if let health, health.startDate == range.start, health.endDate == range.end {
            items += health.metrics.compactMap { metric in
                guard let value = metric.value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return Item(id: Self.healthPrefix + metric.id, category: .health, title: metric.label, detail: value)
            }
        }
        self.items = items
    }

    func document(selecting ids: Set<String>) -> ReportPDFDocument {
        let selected = Dictionary(grouping: items.filter { ids.contains($0.id) }, by: \.category)
        let sections: [ReportPDFSection] = Category.allCases.compactMap { category in
            guard let items = selected[category] else { return nil }
            return ReportPDFSection(title: category.title, items: items.map {
                ReportPDFItem(title: $0.title, detail: $0.detail)
            })
        }
        return ReportPDFDocument(title: "Appointment Preparation", dateRange: dateRangeText, sections: sections)
    }

    static let healthPrefix = "health-"

    static func questionID(_ id: UUID) -> String {
        "question-\(id)"
    }

    private static func firstPositiveDates(
        checkIns: [DailyCheckIn], observations: [DailySymptomObservation],
        episodes: [SymptomEpisode], changes: [SymptomChange]
    ) -> [UUID: Date] {
        let checkInDates = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0.entryDate) })
        let episodeDefinitions = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0.symptomDefinitionID) })
        var dates: [UUID: Date] = [:]
        for observation in observations where (1...3).contains(observation.severity) {
            guard let date = checkInDates[observation.checkInID] else { continue }
            let id = observation.symptomDefinitionID
            dates[id] = min(dates[id] ?? date, date)
        }
        for change in changes where (1...3).contains(change.severity) {
            guard let id = episodeDefinitions[change.episodeID] else { continue }
            dates[id] = min(dates[id] ?? change.timestamp, change.timestamp)
        }
        return dates
    }

    private static func comparisonText(
        _ series: RecoverySeries, scale: Int, periods: RecoveryPeriods, calendar: Calendar, symptom: Bool = false
    ) -> String {
        func text(_ mean: Double?, points: [RecoverySeries.Point]) -> String {
            let dayUnit = periods.days == 1 ? "day" : "days"
            let coverage = "\(points.count) of \(periods.days) \(dayUnit) rated"
            guard let mean else { return "No ratings · " + coverage }
            let average = symptom ? "daily peak average" : "average"
            var result = "\(decimal(mean))/\(scale) \(average) · " + coverage
            if symptom {
                let count = points.filter { $0.value > 0 }.count
                result += count == 1 ? " · 1 day with a positive rating" : " · \(count) days with a positive rating"
            }
            return result
        }

        var lines = [
            "Since visit · " + text(series.currentMean, points: series.current),
            "Before visit (\(dateRangeText(periods.previous, calendar: calendar))) · "
                + text(series.previousMean, points: series.previous)
        ]
        if let change = series.change {
            let magnitude = decimal(abs(change))
            if magnitude == decimal(0) {
                lines.append("Change · No difference at displayed precision")
            } else {
                lines.append("Change · \(change > 0 ? "Up" : "Down") \(magnitude) on the rating scale")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func questionItems(_ events: [JournalEvent]) -> [Item] {
        sorted(events.filter { AppointmentQuestion.matches($0.category) }).compactMap { event in
            guard let text = event.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return Item(id: questionID(event.id), category: .questions, title: text, detail: nil)
        }
    }

    private static func medicationItems(
        _ events: [MedicationEvent], dosePeriods: [MedicationDosePeriod], medications: [Medication],
        range: StatisticsDateRange, calendar: Calendar
    ) -> [Item] {
        let names = Dictionary(uniqueKeysWithValues: medications.map { ($0.id, $0.name) })
        var records = events.filter { range.contains($0.timestamp) }.map { event in
            let name = names[event.medicationID] ?? "Archived medication"
            let change = MedicationEventType.label(for: event.eventType)
            let detail = [dateText(event.timestamp, calendar: calendar, includingTime: true), event.notes]
                .compactMap { $0 }.joined(separator: "\n")
            return (event.timestamp, Item(id: "medication-\(event.id)", category: .medications,
                                          title: "\(name) · \(change)", detail: detail))
        }
        for period in dosePeriods {
            let name = names[period.medicationID] ?? "Archived medication"
            let regimen = [period.doseText, period.frequencyText]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: " · ")
            if range.contains(period.startDate) {
                let detail = [dateText(period.startDate, calendar: calendar), regimen].filter { !$0.isEmpty }
                records.append((period.startDate, Item(id: "dose-start-\(period.id)", category: .medications,
                                                        title: "\(name) · Recorded dose period starts",
                                                        detail: detail.joined(separator: "\n"))))
            }
            if let end = period.endDate, range.contains(end) {
                let detail = [dateText(end, calendar: calendar), regimen].filter { !$0.isEmpty }
                records.append((end, Item(id: "dose-end-\(period.id)", category: .medications,
                                          title: "\(name) · Recorded dose period ends",
                                          detail: detail.joined(separator: "\n"))))
            }
        }
        return records.sorted {
            $0.0 == $1.0 ? $0.1.id < $1.1.id : $0.0 < $1.0
        }.map { $0.1 }
    }

    private static func lifeEventItems(
        _ events: [JournalEvent], range: StatisticsDateRange, calendar: Calendar
    ) -> [Item] {
        sorted(events.filter {
            range.contains($0.timestamp) && JournalEventCategory.isLifeEvent($0.category)
        }).map { event in
            var detail = [dateText(event.timestamp, calendar: calendar, includingTime: true)]
            if let impact = event.impact, (1...3).contains(impact) {
                detail.append("Recorded impact \(impact)/3")
            }
            if let notes = event.notes { detail.append(notes) }
            return Item(id: "event-\(event.id)", category: .events,
                        title: JournalEventCategory.label(for: event.category), detail: detail.joined(separator: "\n"))
        }
    }

    private static func sorted(_ events: [JournalEvent]) -> [JournalEvent] {
        events.sorted {
            $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp
        }
    }

    private static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    private static func dateRangeText(_ range: StatisticsDateRange, calendar: Calendar) -> String {
        dateText(range.start, calendar: calendar) + " – " + dateText(range.end.addingTimeInterval(-1), calendar: calendar)
    }

    private static func dateText(_ date: Date, calendar: Calendar, includingTime: Bool = false) -> String {
        let format = Date.FormatStyle(date: .abbreviated, time: includingTime ? .shortened : .omitted,
                                      calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(format)
    }
}

/// Temporary inactivity clears the readings, but the same visit's checked
/// choices can be restored once HealthKit confirms which readings remain.
struct AppointmentAvailability: Equatable {
    let ids: Set<String>
    let loadingHealth: Bool

    init(items: [AppointmentSummary.Item], loadingHealth: Bool) {
        ids = Set(items.map(\.id))
        self.loadingHealth = loadingHealth
    }

    func retaining(_ selected: Set<String>) -> Set<String> {
        selected.filter { ids.contains($0) || (loadingHealth && $0.hasPrefix(AppointmentSummary.healthPrefix)) }
    }
}
