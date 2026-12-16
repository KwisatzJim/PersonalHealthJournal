import Foundation

struct WeeklyInsights {
    struct Symptom: Identifiable {
        let id: UUID
        let name: String
        let days: Int
        let averageSeverity: Double?
        let ratingCount: Int
        let entries: [SymptomReportEntry]
    }

    let range: StatisticsDateRange
    let symptomDays: Int
    let symptoms: [Symptom]
    let mentalEffort: [DailyCheckIn]
    let difficultDays: Int
    let medicationChanges: [MedicationEvent]

    static func weeks(
        endingBefore date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> (current: StatisticsDateRange, previous: StatisticsDateRange) {
        let end = calendar.startOfDay(for: date)
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -7, to: end)!)
        let previousStart = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -7, to: start)!)
        return (
            StatisticsDateRange(start: start, end: end),
            StatisticsDateRange(start: previousStart, end: start)
        )
    }

    init(
        range: StatisticsDateRange,
        definitions: [SymptomDefinition],
        episodes: [SymptomEpisode],
        changes: [SymptomChange],
        checkIns: [DailyCheckIn],
        observations: [DailySymptomObservation],
        medicationEvents: [MedicationEvent],
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.range = range
        let weekCheckIns = checkIns.filter { range.contains($0.entryDate) }
        let checkInIDs = Set(weekCheckIns.map(\.id))
        let weekChanges = changes.filter { range.contains($0.timestamp) }
        let episodeIDsWithChanges = Set(weekChanges.map(\.episodeID))
        // A legacy episode can have a new observation within this week.
        let relevantEpisodes = episodes.filter {
            range.contains($0.startDate) || episodeIDsWithChanges.contains($0.id)
        }
        let definitionByEpisode = Dictionary(uniqueKeysWithValues: relevantEpisodes.map {
            ($0.id, $0.symptomDefinitionID)
        })
        let definitionsByID = Dictionary(uniqueKeysWithValues: definitions.map { ($0.id, $0) })
        let episodesByDefinition = Dictionary(grouping: relevantEpisodes, by: \.symptomDefinitionID)
        let changesByDefinition = Dictionary(grouping: weekChanges) { definitionByEpisode[$0.episodeID] }
        let observationsByDefinition = Dictionary(
            grouping: observations.filter { $0.severity > 0 && checkInIDs.contains($0.checkInID) },
            by: \.symptomDefinitionID
        )

        let relevantDefinitions = Set(episodesByDefinition.keys).union(observationsByDefinition.keys)
        let summaries = relevantDefinitions.compactMap { definitionID -> Symptom? in
            let definition = definitionsByID[definitionID]
            let entries = SymptomReportEntry.entries(
                definitions: definition.map { [$0] } ?? [],
                episodes: episodesByDefinition[definitionID] ?? [],
                changes: changesByDefinition[definitionID] ?? [],
                checkIns: weekCheckIns,
                observations: observationsByDefinition[definitionID] ?? []
            ).filter { range.contains($0.date) }
            guard let first = entries.first else { return nil }

            let days = Set(entries.map { calendar.startOfDay(for: $0.date) }).count
            let ratings = entries.compactMap(\.severity)
            let average = ratings.isEmpty ? nil : Double(ratings.reduce(0, +)) / Double(ratings.count)
            return Symptom(
                id: definitionID, name: first.name, days: days,
                averageSeverity: average, ratingCount: ratings.count, entries: entries
            )
        }
        symptoms = summaries.sorted { lhs, rhs in
            if lhs.days != rhs.days { return lhs.days > rhs.days }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        symptomDays = Set(summaries.lazy.flatMap(\.entries).map { calendar.startOfDay(for: $0.date) }).count

        let effortRecords = weekCheckIns.filter { $0.mentalEffortTolerance != nil }
        mentalEffort = effortRecords.sorted {
            if $0.entryDate != $1.entryDate { return $0.entryDate < $1.entryDate }
            return $0.id.uuidString < $1.id.uuidString
        }
        difficultDays = Set(
            effortRecords.lazy
                .filter { ($0.mentalEffortTolerance ?? 0) >= 2 }
                .map { calendar.startOfDay(for: $0.entryDate) }
        ).count

        let changeTypes = Set(["medicationStarted", "medicationStopped", "doseChanged"])
        medicationChanges = medicationEvents.filter {
            range.contains($0.timestamp) && changeTypes.contains($0.eventType)
        }.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}
