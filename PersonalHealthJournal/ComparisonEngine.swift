import Foundation

enum ComparisonOutcome: Hashable {
    case mood
    case symptom(UUID)
}

enum ComparisonFactor: Hashable {
    case stressfulEvents
    case mentalEffort
    case functionalImpact
    case medicationChanges
    case lifeEvents
    case health(HealthComparisonMetric)

    var title: String {
        switch self {
        case .stressfulEvents: "Stressful Events"
        case .mentalEffort: "Mental Effort"
        case .functionalImpact: "Functional Impact"
        case .medicationChanges: "Medication Changes"
        case .lifeEvents: "Life Events"
        case .health(let metric): metric.title
        }
    }

    fileprivate func label(for group: Int) -> String {
        switch self {
        case .stressfulEvents:
            group == 1 ? "Stressful event logged" : "No stressful event logged"
        case .mentalEffort:
            RatingOptions.mentalEffortTolerance.first { $0.value == group }?.label ?? "Level \(group)"
        case .functionalImpact:
            RatingOptions.functionalImpact.first { $0.value == group }?.label ?? "Level \(group)"
        case .medicationChanges:
            group == 1 ? "Medication change logged" : "No medication change logged"
        case .lifeEvents:
            group == 1 ? "Life event logged" : "No life event logged"
        case .health:
            "Recorded reading"
        }
    }
}

struct ComparisonEngine {
    struct Pair: Identifiable {
        let date: Date
        let outcome: Double
        let group: Int
        let factorValue: Double

        var id: Date { date }
    }

    struct Group: Identifiable {
        let id: Int
        let label: String
        let mean: Double
        let count: Int
    }

    let pairs: [Pair]
    let groups: [Group]
    let outcomeDayCount: Int
    private let factor: ComparisonFactor
    private let labels: [Int: String]

    init(
        outcome: ComparisonOutcome,
        factor: ComparisonFactor,
        range: StatisticsDateRange,
        checkIns: [DailyCheckIn],
        observations: [DailySymptomObservation],
        episodes: [SymptomEpisode],
        changes: [SymptomChange],
        events: [JournalEvent],
        medicationEvents: [MedicationEvent],
        healthValues: [Date: Double] = [:],
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let periodCheckIns = checkIns.filter { range.contains($0.entryDate) }
        let outcomes: [Date: Int]
        switch outcome {
        case .mood:
            outcomes = Self.dailyCheckInValues(
                periodCheckIns, rating: \.mood, valid: 1...5, calendar: calendar
            )
        case .symptom(let id):
            outcomes = Self.dailySymptomValues(
                id, range: range, checkIns: periodCheckIns, observations: observations,
                episodes: episodes, changes: changes, calendar: calendar
            )
        }

        let pairs: [Pair]
        let labels: [Int: String]
        switch factor {
        case .health(let metric):
            (pairs, labels) = Self.healthPairs(outcomes: outcomes, values: healthValues, metric: metric)
        default:
            let categories = Self.categories(
                for: factor, outcomeDays: outcomes.keys, checkIns: periodCheckIns,
                events: events, medicationEvents: medicationEvents, range: range, calendar: calendar
            )
            pairs = outcomes.compactMap { day, outcome in
                guard let category = categories[day] else { return nil }
                return Pair(date: day, outcome: Double(outcome), group: category, factorValue: Double(category))
            }
            labels = [:]
        }

        self.factor = factor
        self.labels = labels
        self.pairs = pairs.sorted { $0.date > $1.date }
        self.outcomeDayCount = outcomes.count
        self.groups = StatisticsEngine.groupedSummaries(
            pairs.map { PairedMeasurement(value: $0.outcome, group: $0.group) }
        ).compactMap { result in
            guard let mean = result.summary.mean else { return nil }
            return Group(
                id: result.group, label: labels[result.group] ?? factor.label(for: result.group),
                mean: mean, count: result.summary.count
            )
        }
    }

    func label(for group: Int) -> String {
        labels[group] ?? factor.label(for: group)
    }

    func factorText(for pair: Pair) -> String {
        if case .health(let metric) = factor { return metric.format(pair.factorValue) }
        return label(for: pair.group)
    }

    private static func dailyCheckInValues(
        _ checkIns: [DailyCheckIn], rating: KeyPath<DailyCheckIn, Int?>,
        valid: ClosedRange<Int>, calendar: Calendar
    ) -> [Date: Int] {
        // A late-entered check-in on the same day may omit this field.
        // Prefer the latest check-in that actually has a valid rating.
        let ordered = checkIns.sorted { first, second in
            if first.entryDate != second.entryDate { return first.entryDate < second.entryDate }
            if first.modifiedAt != second.modifiedAt { return first.modifiedAt < second.modifiedAt }
            return first.id.uuidString < second.id.uuidString
        }
        return ordered.reduce(into: [:]) { values, checkIn in
            guard let value = checkIn[keyPath: rating], valid.contains(value) else { return }
            values[calendar.startOfDay(for: checkIn.entryDate)] = value
        }
    }

    private static func dailySymptomValues(
        _ symptomID: UUID, range: StatisticsDateRange, checkIns: [DailyCheckIn],
        observations: [DailySymptomObservation], episodes: [SymptomEpisode],
        changes: [SymptomChange], calendar: Calendar
    ) -> [Date: Int] {
        let checkInDates = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0.entryDate) })
        let episodeIDs = Set(episodes.lazy.filter { $0.symptomDefinitionID == symptomID }.map(\.id))
        var values: [Date: Int] = [:]

        func record(_ severity: Int, on date: Date) {
            let day = calendar.startOfDay(for: date)
            values[day] = max(values[day] ?? severity, severity)
        }

        for observation in observations where observation.symptomDefinitionID == symptomID {
            guard let date = checkInDates[observation.checkInID], (0...3).contains(observation.severity) else {
                continue
            }
            record(observation.severity, on: date)
        }
        for change in changes where episodeIDs.contains(change.episodeID) && range.contains(change.timestamp) {
            guard (1...3).contains(change.severity) else { continue }
            record(change.severity, on: change.timestamp)
        }
        return values
    }

    private static func categories(
        for factor: ComparisonFactor, outcomeDays: Dictionary<Date, Int>.Keys, checkIns: [DailyCheckIn],
        events: [JournalEvent], medicationEvents: [MedicationEvent], range: StatisticsDateRange,
        calendar: Calendar
    ) -> [Date: Int] {
        let loggedDates: [Date]
        switch factor {
        case .mentalEffort:
            return dailyCheckInValues(checkIns, rating: \.mentalEffortTolerance, valid: 0...3, calendar: calendar)
        case .functionalImpact:
            return dailyCheckInValues(checkIns, rating: \.functionalImpact, valid: 0...4, calendar: calendar)
        case .stressfulEvents:
            loggedDates = events.filter { $0.category == JournalEventCategory.stressfulEvent.rawValue }.map(\.timestamp)
        case .lifeEvents:
            loggedDates = events.filter {
                JournalEventCategory.isLifeEvent($0.category)
            }.map(\.timestamp)
        case .medicationChanges:
            let changeTypes: Set<String> = [
                MedicationEventType.medicationStarted.rawValue,
                MedicationEventType.medicationStopped.rawValue,
                MedicationEventType.doseChanged.rawValue
            ]
            loggedDates = medicationEvents.filter { changeTypes.contains($0.eventType) }.map(\.timestamp)
        case .health:
            return [:]
        }
        let loggedDays = Set(loggedDates.lazy.filter(range.contains).map(calendar.startOfDay(for:)))
        return Dictionary(uniqueKeysWithValues: outcomeDays.map { ($0, loggedDays.contains($0) ? 1 : 0) })
    }

    private struct HealthDay {
        let date: Date
        let outcome: Double
        let value: Double
        let display: String

        func paired(in group: Int) -> Pair {
            Pair(date: date, outcome: outcome, group: group, factorValue: value)
        }
    }

    private static func healthPairs(
        outcomes: [Date: Int], values: [Date: Double], metric: HealthComparisonMetric
    ) -> ([Pair], [Int: String]) {
        let days: [HealthDay] = outcomes.compactMap { day, outcome in
            guard let reading = values[day], reading.isFinite else { return nil }
            return HealthDay(date: day, outcome: Double(outcome), value: reading, display: metric.format(reading))
        }
        guard let median = StatisticsEngine.summary(of: days.map(\.value)).median else { return ([], [:]) }
        let threshold = metric.format(median)
        let hasLower = days.contains { $0.value < median && $0.display != threshold }
        let hasHigher = days.contains { $0.value > median && $0.display != threshold }

        if hasLower {
            let pairs = days.map {
                $0.paired(in: $0.value < median && $0.display != threshold ? 0 : 1)
            }
            return (pairs, [0: "Below \(threshold)", 1: "\(threshold) or higher"])
        }
        if hasHigher {
            let pairs = days.map {
                $0.paired(in: $0.value > median && $0.display != threshold ? 1 : 0)
            }
            return (pairs, [0: "\(threshold) or lower", 1: "Above \(threshold)"])
        }
        return (days.map { $0.paired(in: 0) }, [0: threshold])
    }
}
