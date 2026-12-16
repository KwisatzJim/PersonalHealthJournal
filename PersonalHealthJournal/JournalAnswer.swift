import Foundation

struct JournalAnswer {
    struct Evidence: Identifiable {
        let id: String
        let date: Date
        let title: String
        let detail: String
        let notes: String?
    }

    struct Finding: Identifiable {
        let id: String
        let title: String
        let detail: String
        let evidence: [Evidence]
    }

    let summary: String
    let period: String
    let findings: [Finding]

    static func calculate(
        plan: JournalQuestionPlan,
        definitions: [SymptomDefinition],
        checkIns: [DailyCheckIn],
        observations: [DailySymptomObservation],
        episodes: [SymptomEpisode],
        changes: [SymptomChange],
        anchor: MedicationEvent? = nil,
        today: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) -> JournalAnswer {
        let names = Dictionary(uniqueKeysWithValues: definitions.map { ($0.id, $0.name) })
        let records: [Record]
        if case .measureChange = plan.intent {
            records = []
        } else {
            records = symptomRecords(
                symptomID: plan.symptomID, checkIns: checkIns, observations: observations, episodes: episodes, changes: changes
            )
        }
        let todayStart = calendar.startOfDay(for: today)

        switch plan.intent {
        case .first, .last, .dates, .count, .frequent:
            return datedAnswer(
                intent: plan.intent, symptomID: plan.symptomID, names: names,
                records: records, range: plan.range, today: today, calendar: calendar
            )
        case .change:
            guard let periods = trendPeriods(range: plan.range, todayStart: todayStart, calendar: calendar) else {
                return Self(summary: "Choose a period with a completed day to compare ratings.",
                            period: "Completed days only", findings: [])
            }
            return trendAnswer(
                symptomRecords: records, names: names, checkIns: [], measures: [],
                periods: periods, anchor: nil, calendar: calendar
            )
        case .medicationChange:
            guard let anchor, medicationChangeTypes.contains(anchor.eventType), anchor.timestamp <= today else {
                return Self(summary: "Select a logged medication start, stop or dose change to see the surrounding ratings.",
                            period: "Around a medication change", findings: [])
            }
            guard let periods = medicationPeriods(
                eventDate: anchor.timestamp, todayStart: todayStart, calendar: calendar
            ) else {
                return Self(summary: "There are no completed days after this entry to compare yet.",
                            period: dateText(anchor.timestamp, calendar: calendar), findings: [])
            }
            return trendAnswer(
                symptomRecords: records, names: names, checkIns: checkIns,
                measures: plan.symptomID == nil ? Measure.allCases : [],
                periods: periods, anchor: anchor, calendar: calendar
            )
        case .measureChange(let measure):
            guard let localMeasure = Measure(measure) else {
                return Self(summary: "No journal ratings are available for this measure.", period: "", findings: [])
            }
            guard let periods = trendPeriods(range: plan.range, todayStart: todayStart, calendar: calendar) else {
                return Self(summary: "Choose a period with a completed day to compare ratings.",
                            period: "Completed days only", findings: [])
            }
            return trendAnswer(
                symptomRecords: [], names: names, checkIns: checkIns, measures: [localMeasure],
                periods: periods, anchor: nil, calendar: calendar
            )
        }
    }

    private static let medicationChangeTypes: Set<String> = [
        MedicationEventType.medicationStarted.rawValue,
        MedicationEventType.medicationStopped.rawValue,
        MedicationEventType.doseChanged.rawValue
    ]

    private struct Record {
        let symptomID: UUID
        let evidence: Evidence
        let severity: Int?

        // A legacy symptom log may be evidence of occurrence without a severity.
        // A Daily Check-In "None" counts for severity comparisons only.
        var isReported: Bool { severity != 0 }
    }

    private static func symptomRecords(
        symptomID: UUID?, checkIns: [DailyCheckIn], observations: [DailySymptomObservation],
        episodes: [SymptomEpisode], changes: [SymptomChange]
    ) -> [Record] {
        let checkInDates = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0.entryDate) })
        let ratingsByEpisode = Dictionary(grouping: changes, by: \.episodeID)
        var records: [Record] = []

        for episode in episodes where symptomID == nil || symptomID == episode.symptomDefinitionID {
            let ratings = ratingsByEpisode[episode.id] ?? []
            let initial = episode.initialRating(in: ratings)
            let severity = initial?.severity
            var notes = [episode.notes].compactMap { $0 }
            if let note = initial?.note, note != episode.notes { notes.append(note) }
            records.append(Record(
                symptomID: episode.symptomDefinitionID,
                evidence: Evidence(id: "log-\(episode.id)", date: episode.startDate, title: "Symptom Log",
                                   detail: severityText(severity), notes: notes.isEmpty ? nil : notes.joined(separator: "\n")),
                severity: severity.flatMap { (1...3).contains($0) ? $0 : nil }
            ))
            for change in ratings where change.id != initial?.id && (1...3).contains(change.severity) {
                records.append(Record(
                    symptomID: episode.symptomDefinitionID,
                    evidence: Evidence(id: "update-\(change.id)", date: change.timestamp, title: "Symptom Update",
                                       detail: severityText(change.severity), notes: change.note),
                    severity: change.severity
                ))
            }
        }

        for observation in observations where symptomID == nil || symptomID == observation.symptomDefinitionID {
            guard let date = checkInDates[observation.checkInID], (0...3).contains(observation.severity) else { continue }
            records.append(Record(
                symptomID: observation.symptomDefinitionID,
                evidence: Evidence(id: "daily-\(observation.id)", date: date, title: "Daily Check-In",
                                   detail: severityText(observation.severity), notes: nil),
                severity: observation.severity
            ))
        }
        return records.sorted {
            if $0.evidence.date != $1.evidence.date { return $0.evidence.date < $1.evidence.date }
            return $0.evidence.id < $1.evidence.id
        }
    }

    private static func severityText(_ severity: Int?) -> String {
        guard let severity, let rating = RatingOptions.severity.first(where: { $0.value == severity }) else {
            return "Severity unrecorded"
        }
        return "\(rating.label) · \(severity)/3 severity"
    }

    private static func datedAnswer(
        intent: JournalQuestionIntent, symptomID: UUID?, names: [UUID: String], records: [Record],
        range: StatisticsDateRange?, today: Date, calendar: Calendar
    ) -> Self {
        let period = range.map { rangeText($0, calendar: calendar) } ?? "All journal dates"
        let eligible = records.filter { record in
            record.isReported && record.evidence.date <= today && (range?.contains(record.evidence.date) ?? true)
        }
        let name = symptomID.flatMap { names[$0] }
        let grouped = Dictionary(grouping: eligible, by: \.symptomID)
        var findings: [(Finding, Int)] = []
        for (id, entries) in grouped {
            let days = Set(entries.map { calendar.startOfDay(for: $0.evidence.date) })
            let title = names[id] ?? "Archived symptom"
            let evidence = entries.map(\.evidence)
            let detail: String
            let supporting: [Evidence]
            if let date = intent == .first ? days.min() : intent == .last ? days.max() : nil {
                let label = intent == .first ? "First recorded day" : "Last recorded day"
                detail = "\(label) · \(dateText(date, calendar: calendar))"
                supporting = evidence.filter { calendar.isDate($0.date, inSameDayAs: date) }
            } else {
                detail = "\(days.count) \(days.count == 1 ? "day recorded" : "days recorded") · "
                    + "\(entries.count) \(entries.count == 1 ? "entry" : "entries")"
                supporting = evidence
            }
            let visibleDetail: String
            if intent == .dates && !days.isEmpty {
                let datePreview = days.sorted().prefix(5).map { dateText($0, calendar: calendar) }.joined(separator: ", ")
                visibleDetail = detail + "\n" + datePreview + (days.count > 5 ? " and \(days.count - 5) more" : "")
            } else {
                visibleDetail = detail
            }
            findings.append((Finding(id: id.uuidString, title: title, detail: visibleDetail, evidence: supporting), days.count))
        }

        let ranked = findings.sorted { first, second in
            if first.1 != second.1 { return first.1 > second.1 }
            return ordered(first.0, second.0)
        }.map(\.0)
        let summary: String
        if ranked.isEmpty {
            summary = name.map { "No matching symptom entries for \($0) were found in this period." }
                ?? "No matching symptom logs were found in this period."
        } else if (intent == .first || intent == .last), let finding = ranked.first, let date = finding.evidence.first?.date {
            let when = dateText(date, calendar: calendar)
            summary = "\(finding.title) was \(intent == .first ? "first" : "last") recorded on \(when)."
        } else if intent == .frequent, let topCount = findings.map(\.1).max() {
            let leaders = findings.filter { $0.1 == topCount }.map(\.0).sorted(by: ordered)
            let names = shortList(leaders.map(\.title))
            let each = leaders.count == 1 ? "" : " each"
            summary = "\(names) topped the list with \(dayCountText(topCount))\(each). Repeated entries on one day count once."
        } else if let first = ranked.first, ranked.count == 1, let count = findings.first?.1 {
            summary = "\(first.title) was recorded on \(dayCountText(count))."
        } else {
            summary = "The journal counts each recorded day once and lists the entries that support it."
        }
        return Self(summary: summary, period: period, findings: ranked)
    }

    private struct Periods {
        let before: StatisticsDateRange
        let after: StatisticsDateRange
        let days: Int
    }

    private static func trendPeriods(range: StatisticsDateRange?, todayStart: Date, calendar: Calendar) -> Periods? {
        let end = calendar.startOfDay(for: min(range?.end ?? todayStart, todayStart))
        let start: Date
        if let range {
            start = calendar.startOfDay(for: range.start)
        } else {
            guard let defaultStart = calendar.date(byAdding: .day, value: -30, to: end) else { return nil }
            start = calendar.startOfDay(for: defaultStart)
        }
        let days = dateCount(from: start, to: end, calendar: calendar)
        guard days > 0, let earlier = calendar.date(byAdding: .day, value: -days, to: start) else { return nil }
        return Periods(before: .init(start: calendar.startOfDay(for: earlier), end: start),
                       after: .init(start: start, end: end), days: days)
    }

    private static func medicationPeriods(eventDate: Date, todayStart: Date, calendar: Calendar) -> Periods? {
        let date = calendar.startOfDay(for: eventDate)
        guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { return nil }
        let start = calendar.startOfDay(for: next)
        let days = min(30, dateCount(from: start, to: todayStart, calendar: calendar))
        guard days > 0, let before = calendar.date(byAdding: .day, value: -days, to: date),
              let after = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
        return Periods(before: .init(start: calendar.startOfDay(for: before), end: date),
                       after: .init(start: start, end: calendar.startOfDay(for: after)), days: days)
    }

    private static func dateCount(from start: Date, to end: Date, calendar: Calendar) -> Int {
        StatisticsDateRange(start: start, end: end).dayCount(calendar: calendar)
    }

    private static func trendAnswer(
        symptomRecords: [Record], names: [UUID: String], checkIns: [DailyCheckIn], measures: [Measure],
        periods: Periods, anchor: MedicationEvent?, calendar: Calendar
    ) -> Self {
        let eligible = symptomRecords.filter { record in
            record.severity != nil
                && (periods.before.contains(record.evidence.date) || periods.after.contains(record.evidence.date))
        }
        let grouped = Dictionary(grouping: eligible, by: \.symptomID)
        var decreases: [String] = []
        var increases: [String] = []
        var coveredSymptoms = 0
        var findings = grouped.map { id, records in
            var peaks: [Date: Int] = [:]
            for record in records {
                guard let severity = record.severity else { continue }
                let day = calendar.startOfDay(for: record.evidence.date)
                peaks[day] = max(peaks[day] ?? severity, severity)
            }
            let title = names[id] ?? "Archived symptom"
            if let delta = completeChange(values: peaks, periods: periods) {
                coveredSymptoms += 1
                if decimal(abs(delta)) != decimal(0) {
                    if delta < 0 { decreases.append(title) }
                    else { increases.append(title) }
                }
            }
            return Finding(id: id.uuidString, title: title,
                           detail: trendText(values: peaks, scale: 3, periods: periods, averageLabel: "average daily peak"),
                           evidence: records.map(\.evidence))
        }.sorted(by: ordered)

        let orderedCheckIns = checkIns.filter {
            periods.before.contains($0.entryDate) || periods.after.contains($0.entryDate)
        }.sorted {
            if $0.entryDate != $1.entryDate { return $0.entryDate < $1.entryDate }
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt < $1.modifiedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        for measure in measures {
            if let finding = measure.finding(in: orderedCheckIns, periods: periods, calendar: calendar) {
                findings.append(finding)
            }
        }

        let before = rangeText(periods.before, calendar: calendar)
        let after = rangeText(periods.after, calendar: calendar)
        var period = "Before · \(before)\nAfter · \(after)"
        if let anchor {
            let detail = dateText(anchor.timestamp, calendar: calendar, includingTime: true)
            period = "\(MedicationEventType.label(for: anchor.eventType)) · \(detail)\n" + period
        }
        let summary: String
        if findings.isEmpty {
            summary = "No matching ratings were recorded in either comparison period."
        } else if anchor == nil {
            var lines: [String] = []
            if !decreases.isEmpty { lines.append("Lower daily peaks · " + shortList(decreases.sorted())) }
            if !increases.isEmpty { lines.append("Higher daily peaks · " + shortList(increases.sorted())) }
            if !grouped.isEmpty {
                if coveredSymptoms > 0 && lines.isEmpty {
                    lines.append("Average daily peaks stayed the same at the displayed precision for symptoms rated every day.")
                }
                if coveredSymptoms < grouped.count {
                    lines.append("Some symptoms had days without ratings. Their recorded averages are shown with coverage.")
                }
            }
            if lines.isEmpty {
                lines.append("The comparison uses recorded daily ratings. A change requires a rating every day in both periods.")
            }
            summary = lines.joined(separator: "\n")
        } else {
            summary = "The records show timing around the selected change. They cannot establish what caused a difference. The day of the change is excluded."
        }
        return Self(summary: summary, period: period, findings: findings)
    }

    private enum Measure: String, CaseIterable {
        case mood, anxiety, energy, functionalImpact, mentalEffort

        init?(_ measure: JournalMeasure) {
            switch measure {
            case .mood: self = .mood
            case .energy: self = .energy
            case .functionalImpact: self = .functionalImpact
            case .mentalEffort: self = .mentalEffort
            case .sleep: return nil
            }
        }

        var title: String {
            switch self {
            case .mood: "Mood"
            case .anxiety: "Anxiety"
            case .energy: "Energy"
            case .functionalImpact: "Impact on normal activities"
            case .mentalEffort: "Mental effort difficulty"
            }
        }

        var options: [RatingOption] {
            switch self {
            case .mood: RatingOptions.mood
            case .anxiety: RatingOptions.severity
            case .energy: RatingOptions.energy
            case .functionalImpact: RatingOptions.functionalImpact
            case .mentalEffort: RatingOptions.mentalEffortTolerance
            }
        }

        func value(in checkIn: DailyCheckIn) -> Int? {
            switch self {
            case .mood: checkIn.mood
            case .anxiety: checkIn.anxiety
            case .energy: checkIn.energy
            case .functionalImpact: checkIn.functionalImpact
            case .mentalEffort: checkIn.mentalEffortTolerance
            }
        }

        func finding(in checkIns: [DailyCheckIn], periods: Periods, calendar: Calendar) -> Finding? {
            let labels = options
            guard let scale = labels.map(\.value).max() else { return nil }
            var entries: [Date: (value: Int, evidence: Evidence)] = [:]
            // The list is already in date and edit order. The latest entry
            // that rates this field takes precedence for its own day.
            for checkIn in checkIns {
                guard let value = value(in: checkIn),
                      let option = labels.first(where: { $0.value == value }) else { continue }
                let day = calendar.startOfDay(for: checkIn.entryDate)
                entries[day] = (value, Evidence(id: "checkin-\(checkIn.id)-\(rawValue)", date: checkIn.entryDate,
                                                title: "Daily Check-In", detail: "\(title) · \(option.label) (\(value)/\(scale))",
                                                notes: nil))
            }
            guard !entries.isEmpty else { return nil }
            let detail = JournalAnswer.trendText(values: entries.mapValues(\.value), scale: scale, periods: periods)
            let evidence = entries.sorted { $0.key < $1.key }.map(\.value.evidence)
            return Finding(id: "measure-\(rawValue)", title: title, detail: detail, evidence: evidence)
        }
    }

    private static func completeChange(values: [Date: Int], periods: Periods) -> Double? {
        let before = values.filter { periods.before.contains($0.key) }.map(\.value)
        let after = values.filter { periods.after.contains($0.key) }.map(\.value)
        guard before.count == periods.days, after.count == periods.days else { return nil }
        return Double(after.reduce(0, +) - before.reduce(0, +)) / Double(periods.days)
    }

    private static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    private static func dayCountText(_ count: Int) -> String {
        "\(count) \(count == 1 ? "day" : "days")"
    }

    private static func shortList(_ names: [String]) -> String {
        let preview = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? preview + " and \(names.count - 3) more" : preview
    }

    private static func trendText(
        values: [Date: Int], scale: Int, periods: Periods, averageLabel: String = "average"
    ) -> String {
        let before = values.filter { periods.before.contains($0.key) }.map(\.value)
        let after = values.filter { periods.after.contains($0.key) }.map(\.value)
        func mean(_ values: [Int]) -> Double? {
            guard !values.isEmpty else { return nil }
            return Double(values.reduce(0, +)) / Double(values.count)
        }
        let beforeMean = mean(before)
        let afterMean = mean(after)
        func row(_ title: String, _ average: Double?, _ count: Int) -> String {
            let rating = average.map { "\(decimal($0))/\(scale) \(averageLabel)" } ?? "No ratings"
            return "\(title) · \(rating) · \(count) of \(periods.days) days with ratings"
        }
        var rows = [row("Before", beforeMean, before.count), row("After", afterMean, after.count)]
        if before.count == periods.days, after.count == periods.days, let beforeMean, let afterMean {
            let delta = afterMean - beforeMean
            let amount = decimal(abs(delta))
            rows.append(amount == decimal(0)
                        ? "No change at displayed precision"
                        : "\(delta > 0 ? "Up" : "Down") \(amount) on the recorded rating scale")
        } else {
            rows.append("A change needs ratings for every day in both periods.")
        }
        return rows.joined(separator: "\n")
    }

    private static func ordered(_ first: Finding, _ second: Finding) -> Bool {
        let result = first.title.localizedStandardCompare(second.title)
        return result == .orderedSame ? first.id < second.id : result == .orderedAscending
    }

    private static func rangeText(_ range: StatisticsDateRange, calendar: Calendar) -> String {
        let first = dateText(range.start, calendar: calendar)
        let last = dateText(range.end.addingTimeInterval(-1), calendar: calendar)
        return first == last ? first : "\(first) – \(last)"
    }

    private static func dateText(_ date: Date, calendar: Calendar, includingTime: Bool = false) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: includingTime ? .shortened : .omitted,
                                        calendar: calendar, timeZone: calendar.timeZone))
    }
}
