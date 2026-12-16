import Foundation

struct RecoveryPeriods: Equatable {
    let days: Int
    let current: StatisticsDateRange
    let previous: StatisticsDateRange

    var combined: StatisticsDateRange {
        StatisticsDateRange(start: previous.start, end: current.end)
    }

    init(days: Int, endingBefore date: Date, calendar: Calendar = .autoupdatingCurrent) {
        precondition(days > 0)
        self.days = days
        let end = calendar.startOfDay(for: date)
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -days, to: end)!)
        let previousStart = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -days, to: start)!)
        current = StatisticsDateRange(start: start, end: end)
        previous = StatisticsDateRange(start: previousStart, end: start)
    }
}

struct RecoverySeries {
    struct Point: Identifiable {
        let date: Date
        let value: Double

        var id: Date { date }
    }

    let current: [Point]
    let previous: [Point]
    let currentMean: Double?
    let previousMean: Double?
    let change: Double?

    init(values: [Date: Double], periods: RecoveryPeriods, calendar: Calendar = .autoupdatingCurrent) {
        // Keep one value per local date. The latest valid timestamp wins if
        // input contains more than one value for a date.
        let range = periods.combined
        let recorded = values.filter { range.contains($0.key) && $0.value.isFinite }
        var byDay: [Date: Double] = [:]
        for (date, value) in recorded.sorted(by: { $0.key < $1.key }) {
            byDay[calendar.startOfDay(for: date)] = value
        }

        var current: [Point] = []
        var previous: [Point] = []
        for (date, value) in byDay.sorted(by: { $0.key < $1.key }) {
            let point = Point(date: date, value: value)
            if periods.current.contains(date) {
                current.append(point)
            } else if periods.previous.contains(date) {
                previous.append(point)
            }
        }
        self.current = current
        self.previous = previous

        let currentMean = Self.mean(current)
        let previousMean = Self.mean(previous)
        self.currentMean = currentMean
        self.previousMean = previousMean
        if current.count == periods.days, previous.count == periods.days,
           let currentMean, let previousMean {
            let difference = currentMean - previousMean
            change = difference.isFinite ? difference : nil
        } else {
            change = nil
        }
    }

    private static func mean(_ points: [Point]) -> Double? {
        guard !points.isEmpty else { return nil }
        let average = points.reduce(0) { $0 + $1.value } / Double(points.count)
        return average.isFinite ? average : nil
    }
}

struct RecoveryDashboard {
    struct Symptom: Identifiable {
        let id: UUID
        let name: String
        let category: String
        let series: RecoverySeries
    }

    let mentalEffort: RecoverySeries
    let functionalImpact: RecoverySeries
    let mood: RecoverySeries
    let anxiety: RecoverySeries
    let energy: RecoverySeries
    let symptoms: [Symptom]
    let medicationChanges: [MedicationEvent]

    init(
        periods: RecoveryPeriods,
        definitions: [SymptomDefinition],
        checkIns: [DailyCheckIn],
        observations: [DailySymptomObservation],
        episodes: [SymptomEpisode],
        changes: [SymptomChange],
        medicationEvents: [MedicationEvent],
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let range = periods.combined
        let orderedCheckIns = checkIns.filter { range.contains($0.entryDate) }.sorted { first, second in
            if first.entryDate != second.entryDate { return first.entryDate < second.entryDate }
            if first.modifiedAt != second.modifiedAt { return first.modifiedAt < second.modifiedAt }
            return first.id.uuidString < second.id.uuidString
        }
        let checkInDays = Dictionary(uniqueKeysWithValues: orderedCheckIns.map {
            ($0.id, calendar.startOfDay(for: $0.entryDate))
        })

        func checkInSeries(_ field: KeyPath<DailyCheckIn, Int?>, valid: ClosedRange<Int>) -> RecoverySeries {
            // Later check-ins override only the fields they actually rate.
            let values: [Date: Double] = orderedCheckIns.reduce(into: [:]) { values, checkIn in
                if let value = checkIn[keyPath: field], valid.contains(value), let day = checkInDays[checkIn.id] {
                    values[day] = Double(value)
                }
            }
            return RecoverySeries(values: values, periods: periods, calendar: calendar)
        }

        mentalEffort = checkInSeries(\.mentalEffortTolerance, valid: 0...3)
        functionalImpact = checkInSeries(\.functionalImpact, valid: 0...4)
        mood = checkInSeries(\.mood, valid: 1...5)
        anxiety = checkInSeries(\.anxiety, valid: 0...3)
        energy = checkInSeries(\.energy, valid: 1...5)

        let episodeDefinitions = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0.symptomDefinitionID) })
        let definitionsByID = Dictionary(uniqueKeysWithValues: definitions.map { ($0.id, $0) })
        var valuesBySymptom: [UUID: [Date: Double]] = [:]

        func recordSeverity(_ severity: Int, for symptomID: UUID, day: Date) {
            let previous = valuesBySymptom[symptomID]?[day] ?? 0
            valuesBySymptom[symptomID, default: [:]][day] = max(previous, Double(severity))
        }

        for observation in observations where (0...3).contains(observation.severity) {
            guard let day = checkInDays[observation.checkInID] else { continue }
            recordSeverity(observation.severity, for: observation.symptomDefinitionID, day: day)
        }
        for change in changes where range.contains(change.timestamp) && (1...3).contains(change.severity) {
            guard let symptomID = episodeDefinitions[change.episodeID] else { continue }
            recordSeverity(change.severity, for: symptomID, day: calendar.startOfDay(for: change.timestamp))
        }

        symptoms = valuesBySymptom.map { id, values in
            let definition = definitionsByID[id]
            return Symptom(
                id: id,
                name: definition?.name ?? "Archived Symptom",
                category: definition?.category ?? "Other",
                series: RecoverySeries(values: values, periods: periods, calendar: calendar)
            )
        }.sorted { first, second in
            let nameOrder = first.name.localizedStandardCompare(second.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return first.id.uuidString < second.id.uuidString
        }

        let changeTypes: Set<String> = [
            MedicationEventType.medicationStarted.rawValue,
            MedicationEventType.medicationStopped.rawValue,
            MedicationEventType.doseChanged.rawValue
        ]
        medicationChanges = medicationEvents.filter {
            range.contains($0.timestamp) && changeTypes.contains($0.eventType)
        }.sorted { first, second in
            if first.timestamp != second.timestamp { return first.timestamp > second.timestamp }
            return first.id.uuidString < second.id.uuidString
        }
    }
}

/// Keep permission limits and read failures specific to the affected period.
struct RecoveryHealth {
    let series: RecoverySeries
    let current: Coverage
    let previous: Coverage

    enum Coverage: Equatable {
        case available, limited, unavailable

        var emptyLabel: String {
            switch self {
            case .available: "No data"
            case .limited: "Limited history"
            case .unavailable: "Unavailable"
            }
        }

        init(_ result: HealthComparisonSeries?) {
            guard let result else { self = .unavailable; return }
            self = result.limited ? .limited : .available
        }
    }

    static func change(for series: RecoverySeries, current: Coverage, previous: Coverage) -> Double? {
        guard current == .available, previous == .available else { return nil }
        return series.change
    }

    @MainActor
    static func load(
        periods: RecoveryPeriods, calendar: Calendar = .autoupdatingCurrent,
        read: (StatisticsDateRange) async throws -> HealthComparisonSeries
    ) async -> Self {
        let current = try? await read(periods.current)
        let previous = Task.isCancelled ? nil : try? await read(periods.previous)
        let recent = current?.values.filter { periods.current.contains($0.key) } ?? [:]
        let older = previous?.values.filter { periods.previous.contains($0.key) } ?? [:]
        let values = recent.merging(older) { first, _ in first }
        return Self(
            series: RecoverySeries(values: values, periods: periods, calendar: calendar),
            current: Coverage(current), previous: Coverage(previous)
        )
    }
}
