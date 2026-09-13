import Charts
import SwiftData
import SwiftUI

struct TrendsView: View {
    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptomDefinitions: [SymptomDefinition]
    @Query private var observations: [DailySymptomObservation]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]

    @State private var selectedRange = TrendRange.thirtyDays
    @StateObject private var healthKit = HealthKitService()

    var body: some View {
        List {
            Section {
                Picker("Date Range", selection: $selectedRange) {
                    ForEach(TrendRange.allCases) { range in
                        Text(range.title).tag(range)
                    }
                }
                .pickerStyle(.segmented)

                NavigationLink("Compare Local Data") {
                    LocalComparisonView(selectedRange: selectedRange)
                }
            }

            Section("Mood") {
                if let currentMean = moodComparison.currentMean {
                    LabeledContent("Average", value: currentMean.formatted(.number.precision(.fractionLength(1))) + " / 5")
                    LabeledContent(
                        "Previous period",
                        value: previousMoodText
                    )
                } else {
                    Text("No mood ratings in this period.")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Most Frequent Symptoms") {
                if frequentSymptoms.isEmpty {
                    Text("No symptoms reported in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(frequentSymptoms) { symptom in
                        NavigationLink {
                            SymptomTrendView(
                                symptom: symptom.definition,
                                selectedRange: selectedRange
                            )
                        } label: {
                            LabeledContent(symptom.definition.name, value: dayText(symptom.days))
                        }
                    }
                }
            }

            ForEach(healthSections, id: \.self) { section in
                Section {
                    if healthKit.isLoadingTrends {
                        ProgressView("Loading Apple Health data…")
                    } else {
                        ForEach(healthMetrics(in: section)) { metric in
                            LabeledContent {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(metric.currentValue ?? "No data")
                                    Text("Previous: \(metric.previousValue ?? "No data")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } label: {
                                Text(metric.label)
                            }
                        }
                    }
                } header: {
                    Text(section)
                } footer: {
                    Text("Source: Apple Health. Missing values remain missing.")
                }
            }

            Section("Impact on Normal Activities") {
                if functionalImpactCounts.isEmpty {
                    Text("No functional-impact ratings in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(functionalImpactCounts, id: \.value) { item in
                        LabeledContent(functionalImpactLabel(item.value), value: dayText(item.count))
                    }
                }
            }
        }
        .navigationTitle("Trends")
        .task(id: selectedRange) {
            await healthKit.loadTrends(in: dateRange)
        }
    }

    private var dateRange: StatisticsDateRange {
        selectedRange.dateRange(endingOn: .now)
    }

    private var healthSections: [String] {
        ["Sleep", "Activity", "Cardiovascular", "Body Measurements"]
    }

    private func healthMetrics(in section: String) -> [HealthTrendMetric] {
        healthKit.trendMetrics.filter { $0.section == section }
    }

    private var moodComparison: PeriodComparison {
        StatisticsEngine.comparePeriods(
            current: checkIns.compactMap { dateRange.contains($0.entryDate) ? $0.mood.map(Double.init) : nil },
            previous: checkIns.compactMap { dateRange.previousPeriod.contains($0.entryDate) ? $0.mood.map(Double.init) : nil }
        )
    }

    private var frequentSymptoms: [SymptomFrequency] {
        let checkInDates = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0.entryDate) })
        var datesBySymptom: [UUID: Set<Date>] = [:]
        let calendar = Calendar.autoupdatingCurrent

        for observation in observations where observation.severity > 0 {
            guard let date = checkInDates[observation.checkInID], dateRange.contains(date) else { continue }
            datesBySymptom[observation.symptomDefinitionID, default: []]
                .insert(calendar.startOfDay(for: date))
        }

        for episode in episodes where dateRange.contains(episode.startDate) {
            datesBySymptom[episode.symptomDefinitionID, default: []]
                .insert(calendar.startOfDay(for: episode.startDate))
        }

        return symptomDefinitions.compactMap { definition in
            guard let dates = datesBySymptom[definition.id], !dates.isEmpty else { return nil }
            return SymptomFrequency(definition: definition, days: dates.count)
        }
        .sorted {
            $0.days == $1.days
                ? $0.definition.name.localizedCaseInsensitiveCompare($1.definition.name) == .orderedAscending
                : $0.days > $1.days
        }
        .prefix(5)
        .map { $0 }
    }

    private var previousMoodText: String {
        guard let mean = moodComparison.previousMean else { return "No data" }
        return mean.formatted(.number.precision(.fractionLength(1))) + " / 5"
    }

    private var functionalImpactCounts: [(value: Int, count: Int)] {
        let values = checkIns.compactMap {
            dateRange.contains($0.entryDate) ? $0.functionalImpact : nil
        }
        let counts = StatisticsEngine.frequency(of: values)
        return counts.map { (value: $0.key, count: $0.value) }.sorted { $0.value < $1.value }
    }

    private func dayText(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(count) days"
    }

    private func functionalImpactLabel(_ value: Int) -> String {
        switch value {
        case 0: "None"
        case 1: "A little"
        case 2: "Moderately"
        case 3: "A lot"
        case 4: "Unable"
        default: "Level \(value)"
        }
    }
}

private struct LocalComparisonView: View {
    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptomDefinitions: [SymptomDefinition]
    @Query private var observations: [DailySymptomObservation]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @Query private var events: [JournalEvent]

    let selectedRange: TrendRange

    @State private var outcome = ComparisonOutcome.mood
    @State private var factor = ComparisonFactor.stressfulEvents

    var body: some View {
        List {
            Section("Choose Data") {
                Picker("Measure", selection: $outcome) {
                    Text("Mood").tag(ComparisonOutcome.mood)
                    ForEach(activeSymptoms) { symptom in
                        Text(symptom.name).tag(ComparisonOutcome.symptom(symptom.id))
                    }
                }

                Picker("Compare with", selection: $factor) {
                    ForEach(ComparisonFactor.allCases) { factor in
                        Text(factor.title).tag(factor)
                    }
                }
            }

            Section {
                if groupedResults.isEmpty {
                    Text("No days contain both selected measurements in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    Chart(groupedResults) { result in
                        BarMark(
                            x: .value("Group", factor.label(for: result.group)),
                            y: .value("Average", result.summary.mean ?? 0)
                        )
                    }
                    .frame(height: 220)
                    .accessibilityLabel(comparisonTitle)
                    .accessibilityValue(chartAccessibilityValue)

                    ForEach(groupedResults) { result in
                        LabeledContent {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(averageText(result.summary.mean))
                                Text(sampleText(result.summary.count))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } label: {
                            Text(factor.label(for: result.group))
                        }
                    }
                }
            } header: {
                Text(comparisonTitle)
            } footer: {
                Text("This shows a comparison in your recorded data. It does not show that one factor caused another.")
            }

            Section {
                LabeledContent("Days with both measurements", value: "\(measurements.count)")
            }
        }
        .navigationTitle("Compare")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var chartAccessibilityValue: String {
        groupedResults.map {
            "\(factor.label(for: $0.group)): \(averageText($0.summary.mean)), \(sampleText($0.summary.count))"
        }.joined(separator: "; ")
    }

    private var dateRange: StatisticsDateRange {
        selectedRange.dateRange(endingOn: .now)
    }

    private var activeSymptoms: [SymptomDefinition] {
        symptomDefinitions
            .filter(\.isActive)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var comparisonTitle: String {
        "\(outcomeName) vs \(factor.title)"
    }

    private var outcomeName: String {
        switch outcome {
        case .mood:
            "Mood"
        case .symptom(let id):
            symptomDefinitions.first { $0.id == id }?.name ?? "Symptom"
        }
    }

    private var measurements: [PairedMeasurement] {
        let calendar = Calendar.autoupdatingCurrent
        let outcomes = outcomeValuesByDay(calendar: calendar)
        let checkInsByDay = checkIns
            .filter { dateRange.contains($0.entryDate) }
            .reduce(into: [Date: DailyCheckIn]()) { result, checkIn in
                result[calendar.startOfDay(for: checkIn.entryDate)] = checkIn
            }
        let stressfulDays = Set(events.compactMap { event -> Date? in
            guard event.category == JournalEventCategory.stressfulEvent.rawValue,
                  dateRange.contains(event.timestamp) else { return nil }
            return calendar.startOfDay(for: event.timestamp)
        })

        return outcomes.compactMap { day, value in
            let group: Int?
            switch factor {
            case .stressfulEvents:
                group = stressfulDays.contains(day) ? 1 : 0
            case .mentalEffort:
                group = checkInsByDay[day]?.mentalEffortTolerance
            case .functionalImpact:
                group = checkInsByDay[day]?.functionalImpact
            }
            return group.map { PairedMeasurement(value: value, group: $0) }
        }
    }

    private var groupedResults: [ComparisonResult] {
        StatisticsEngine.groupedSummaries(measurements).map {
            ComparisonResult(group: $0.group, summary: $0.summary)
        }
    }

    private func outcomeValuesByDay(calendar: Calendar) -> [Date: Double] {
        switch outcome {
        case .mood:
            return checkIns.reduce(into: [:]) { result, checkIn in
                guard dateRange.contains(checkIn.entryDate), let mood = checkIn.mood else { return }
                result[calendar.startOfDay(for: checkIn.entryDate)] = Double(mood)
            }
        case .symptom(let symptomID):
            let checkInDates = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0.entryDate) })
            var severities: [Date: Int] = [:]

            for observation in observations where observation.symptomDefinitionID == symptomID {
                guard let date = checkInDates[observation.checkInID], dateRange.contains(date) else { continue }
                let day = calendar.startOfDay(for: date)
                severities[day] = max(severities[day] ?? 0, observation.severity)
            }

            let episodeIDs = Set(episodes.filter { $0.symptomDefinitionID == symptomID }.map(\.id))
            for change in changes where episodeIDs.contains(change.episodeID) && dateRange.contains(change.timestamp) {
                let day = calendar.startOfDay(for: change.timestamp)
                severities[day] = max(severities[day] ?? 0, change.severity)
            }

            return severities.mapValues(Double.init)
        }
    }

    private func averageText(_ mean: Double?) -> String {
        guard let mean else { return "No data" }
        return "Average \(mean.formatted(.number.precision(.fractionLength(1))))"
    }

    private func sampleText(_ count: Int) -> String {
        count == 1 ? "1 paired day" : "\(count) paired days"
    }
}

private struct SymptomTrendView: View {
    @Query private var checkIns: [DailyCheckIn]
    @Query private var observations: [DailySymptomObservation]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]

    let symptom: SymptomDefinition
    let selectedRange: TrendRange

    var body: some View {
        List {
            Section("Summary") {
                LabeledContent("Days reported", value: "\(reportedDays) / \(selectedRange.days)")
                LabeledContent("Moderate / severe", value: dayText(moderateOrSevereDays))
                LabeledContent("Average severity", value: averageSeverityText)
                LabeledContent("Longest episode", value: longestEpisodeText)
            }

            Section("Severity Over Time") {
                if chartPoints.isEmpty {
                    Text("No severity ratings in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    Chart(chartPoints) { point in
                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Severity", point.severity)
                        )
                        .interpolationMethod(.stepEnd)

                        PointMark(
                            x: .value("Date", point.date),
                            y: .value("Severity", point.severity)
                        )
                    }
                    .chartYScale(domain: 0...3)
                    .chartYAxis {
                        AxisMarks(values: [0, 1, 2, 3])
                    }
                    .frame(height: 220)
                    .accessibilityLabel("Severity over time")
                    .accessibilityValue(chartPoints.map {
                        "\($0.date.formatted(date: .abbreviated, time: .omitted)): \(accessibleSeverityLabel($0.severity))"
                    }.joined(separator: "; "))
                }
            }
        }
        .navigationTitle(symptom.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var dateRange: StatisticsDateRange {
        selectedRange.dateRange(endingOn: .now)
    }

    private var chartPoints: [SymptomTrendPoint] {
        let checkInDates = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0.entryDate) })
        var points = observations.compactMap { observation -> SymptomTrendPoint? in
            guard observation.symptomDefinitionID == symptom.id,
                  observation.severity > 0,
                  let date = checkInDates[observation.checkInID],
                  dateRange.contains(date) else { return nil }
            return SymptomTrendPoint(date: date, severity: observation.severity)
        }

        let symptomEpisodeIDs = Set(
            episodes.filter { $0.symptomDefinitionID == symptom.id }.map(\.id)
        )
        points += changes.compactMap { change in
            guard symptomEpisodeIDs.contains(change.episodeID),
                  change.severity > 0,
                  dateRange.contains(change.timestamp) else { return nil }
            return SymptomTrendPoint(date: change.timestamp, severity: change.severity)
        }

        return points.sorted { $0.date < $1.date }
    }

    private var severityByDay: [Date: Int] {
        let calendar = Calendar.autoupdatingCurrent
        return chartPoints.reduce(into: [:]) { result, point in
            let day = calendar.startOfDay(for: point.date)
            result[day] = max(result[day] ?? 0, point.severity)
        }
    }

    private var reportedDays: Int {
        severityByDay.count
    }

    private var moderateOrSevereDays: Int {
        severityByDay.values.filter { $0 >= 2 }.count
    }

    private var averageSeverityText: String {
        guard let mean = StatisticsEngine.summary(of: chartPoints.map(\.severity)).mean else {
            return "No data"
        }
        return mean.formatted(.number.precision(.fractionLength(1)))
    }

    private var longestEpisodeText: String {
        let durations = episodes.compactMap { episode -> TimeInterval? in
            guard episode.symptomDefinitionID == symptom.id,
                  dateRange.contains(episode.startDate) else { return nil }
            return StatisticsEngine.episodeDuration(
                start: episode.startDate,
                end: episode.endDate ?? .now
            )
        }
        guard let duration = durations.max() else { return "No episodes" }

        let totalMinutes = Int(duration / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return hours == 0 ? "\(minutes) min" : "\(hours) hr \(minutes) min"
    }

    private func dayText(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(count) days"
    }

    private func accessibleSeverityLabel(_ severity: Int) -> String {
        switch severity {
        case 1: "Mild"
        case 2: "Moderate"
        case 3: "Severe"
        default: "Not rated"
        }
    }
}

private enum TrendRange: Int, CaseIterable, Identifiable {
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90

    var id: Int { rawValue }
    var days: Int { rawValue }
    var title: String { "\(rawValue) Days" }

    func dateRange(endingOn date: Date) -> StatisticsDateRange {
        StatisticsDateRange.lastDays(rawValue, endingOn: date)
    }
}

private struct SymptomFrequency: Identifiable {
    let definition: SymptomDefinition
    let days: Int

    var id: UUID { definition.id }
}

private struct SymptomTrendPoint: Identifiable {
    let id = UUID()
    let date: Date
    let severity: Int
}

private enum ComparisonOutcome: Hashable {
    case mood
    case symptom(UUID)
}

private enum ComparisonFactor: String, CaseIterable, Identifiable {
    case stressfulEvents
    case mentalEffort
    case functionalImpact

    var id: Self { self }

    var title: String {
        switch self {
        case .stressfulEvents: "Stressful Events"
        case .mentalEffort: "Mental Effort"
        case .functionalImpact: "Functional Impact"
        }
    }

    func label(for value: Int) -> String {
        switch self {
        case .stressfulEvents:
            value == 1 ? "Stressful event" : "No stressful event"
        case .mentalEffort:
            switch value {
            case 0: "Normal"
            case 1: "Some difficulty"
            case 2: "Significant difficulty"
            case 3: "Had to stop"
            default: "Level \(value)"
            }
        case .functionalImpact:
            switch value {
            case 0: "None"
            case 1: "A little"
            case 2: "Moderately"
            case 3: "A lot"
            case 4: "Unable"
            default: "Level \(value)"
            }
        }
    }
}

private struct ComparisonResult: Identifiable {
    let group: Int
    let summary: NumericSummary

    var id: Int { group }
}
