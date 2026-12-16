import Charts
import SwiftData
import SwiftUI

struct TrendsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var today = Date.now
    @State private var loadedRange: StatisticsDateRange?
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

                NavigationLink {
                    RecoveryDashboardView(initialDays: selectedRange.days)
                } label: {
                    Label("Recovery and Function", systemImage: "chart.xyaxis.line")
                }

                NavigationLink("Compare Symptoms & Health") {
                    ComparisonView(selectedRange: selectedRange)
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

            if healthKit.historyUnavailable {
                Text(healthKit.historyWarning).foregroundStyle(.secondary)
            }

            ForEach(healthKit.historyUnavailable ? [] : healthSections, id: \.self) { section in
                Section {
                    if scenePhase != .active || loadedRange != dateRange || healthKit.isLoadingTrends {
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
                    Text("Source: Apple Health. Partial history means access covers only part of the period. Missing readings are excluded.")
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
        .onAppear { today = .now }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .onChange(of: scenePhase) { if scenePhase == .active { today = .now } }
        .task(id: scenePhase == .active ? dateRange : nil) {
            loadedRange = nil
            guard scenePhase == .active else { return }
            let range = dateRange
            await healthKit.loadTrends(in: range)
            if !Task.isCancelled { loadedRange = range }
        }
    }

    private var dateRange: StatisticsDateRange {
        selectedRange.dateRange(endingOn: today)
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

private struct ComparisonView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptomDefinitions: [SymptomDefinition]
    @Query private var observations: [DailySymptomObservation]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @Query private var events: [JournalEvent]
    @Query private var medicationEvents: [MedicationEvent]
    @StateObject private var healthKit = HealthKitService()
    @State private var selectedRange: TrendRange
    @State private var outcome = ComparisonOutcome.mood
    @State private var factor = ComparisonFactor.stressfulEvents
    @State private var today = Date.now
    @State private var retry = 0
    @State private var loaded: Request?
    @State private var series: HealthComparisonSeries?

    private struct Request: Equatable {
        let metric: HealthComparisonMetric
        let range: StatisticsDateRange
        let retry: Int
    }

    init(selectedRange: TrendRange) {
        _selectedRange = State(initialValue: selectedRange)
    }

    private var metric: HealthComparisonMetric? {
        if case let .health(value) = factor { return value }
        return nil
    }

    private var range: StatisticsDateRange {
        let calendar = Calendar.autoupdatingCurrent
        // The original journal comparisons include today. Health totals need
        // completed days so a morning's activity isn't treated as a full day.
        let endDay = calendar.date(byAdding: .day, value: metric == nil ? 1 : 0, to: today)!
        let firstDay = calendar.date(byAdding: .day, value: -selectedRange.days, to: endDay)!
        return StatisticsDateRange(start: calendar.startOfDay(for: firstDay), end: calendar.startOfDay(for: endDay))
    }

    var body: some View {
        let dates = range
        let request = metric.map { Request(metric: $0, range: dates, retry: retry) }
        List {
            selection(dates)
            if let request {
                if scenePhase != .active || loaded != request {
                    ProgressView("Loading Apple Health readings…")
                } else if let series {
                    results(in: dates, health: series)
                } else {
                    Section {
                        Text("Couldn’t load this measurement from Apple Health.")
                        Button("Try Again") { retry += 1 }
                        accessLink
                    }
                }
            } else {
                results(in: dates, health: nil)
            }
        }
        .navigationTitle("Compare")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { today = .now }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .onChange(of: scenePhase) {
            if scenePhase == .active { today = .now }
        }
        .task(id: scenePhase == .active ? request : nil) {
            loaded = nil
            series = nil
            guard let request, scenePhase == .active else { return }
            let result = try? await healthKit.comparisonSeries(for: request.metric, in: request.range)
            guard !Task.isCancelled else { return }
            series = result
            loaded = request
        }
    }

    private func selection(_ range: StatisticsDateRange) -> some View {
        Section {
            Picker("Date range", selection: $selectedRange) {
                ForEach(TrendRange.allCases) { period in
                    Text(period.title).tag(period)
                }
            }
            .pickerStyle(.segmented)
            Picker("Measure", selection: $outcome) {
                Text("Mood").tag(ComparisonOutcome.mood)
                ForEach(symptomDefinitions.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }) { symptom in
                    Text(symptom.isActive ? symptom.name : "\(symptom.name) (Archived)")
                        .tag(ComparisonOutcome.symptom(symptom.id))
                }
            }
            Picker("Compare with", selection: $factor) {
                Section("Journal") {
                    ForEach([ComparisonFactor.stressfulEvents, .mentalEffort, .functionalImpact,
                             .medicationChanges, .lifeEvents], id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                Section("Apple Health") {
                    ForEach(HealthComparisonMetric.allCases) { item in
                        Text(item.title).tag(ComparisonFactor.health(item))
                    }
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text(range.start.formatted(date: .abbreviated, time: .omitted) + " – " +
                     range.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted))
                Text(outcome == .mood
                     ? "Mood uses the daily rating from 1 to 5."
                     : "Each day uses its highest recorded severity, from 0 to 3. Missing ratings are excluded.")
                Text(factorExplanation)
            }
        }
    }

    private var factorExplanation: String {
        switch factor {
        case .stressfulEvents, .lifeEvents:
            "Days are grouped by whether you logged an event. An empty log does not rule out an event."
        case .medicationChanges:
            "Includes logged medication starts, stops and dose changes on the same day. A change may come before or after the rating."
        case .mentalEffort, .functionalImpact:
            "Only days with both ratings are included."
        case .health(.sleep):
            "Completed days only. Prior-night sleep includes recorded sleep from 6 p.m. the previous evening until noon on the rating date."
        case .health(.steps), .health(.exercise):
            "Uses daily totals for completed days with readings. Missing activity is excluded."
        case .health(.walkingSteadiness):
            "Walking steadiness can cover several days. Each reading counts only on its end date. Days without a reading are skipped."
        case .health:
            "Uses the average of readings ending on each completed day."
        }
    }

    private var outcomeName: String {
        switch outcome {
        case .mood: "Mood"
        case .symptom(let id): symptomDefinitions.first { $0.id == id }?.name ?? "Symptom"
        }
    }

    @ViewBuilder private var accessLink: some View {
        if metric == .walkingSteadiness {
            NavigationLink("Walking Steadiness Access") { ExpandedHealthView() }
        } else {
            NavigationLink("Review Apple Health Access") { HealthDataView() }
        }
    }

    @ViewBuilder
    private func results(in dates: StatisticsDateRange, health: HealthComparisonSeries?) -> some View {
        let data = ComparisonEngine(
            outcome: outcome, factor: factor, range: dates, checkIns: checkIns, observations: observations,
            episodes: episodes, changes: changes, events: events, medicationEvents: medicationEvents,
            healthValues: health?.values ?? [:]
        )
        Section {
            LabeledContent("Days with a rating", value: String(data.outcomeDayCount))
            if let health {
                LabeledContent("Days with Health readings", value: String(health.values.count))
                if health.limited {
                    Label("Apple Health limits the history available for this period.", systemImage: "clock")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            LabeledContent("Paired days", value: String(data.pairs.count)).font(.headline)
            if data.pairs.isEmpty {
                Text("No matching days. Try another measure or a longer period.").foregroundStyle(.secondary)
            }
            if let health, health.values.isEmpty { accessLink }
        } header: {
            Text(outcomeName + " vs " + factor.title)
        }

        if !data.groups.isEmpty {
            Section {
                if data.groups.count > 1 {
                    Chart(data.groups) { group in
                        BarMark(x: .value("Average", group.mean), y: .value("Group", group.label))
                            .cornerRadius(4)
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading) { _ in AxisValueLabel() }
                    }
                    .chartXScale(domain: 0.0...(outcome == .mood ? 5.0 : 3.0))
                    .frame(height: CGFloat(data.groups.count * 50 + 30))
                    .accessibilityLabel(outcomeName + " by " + factor.title)
                } else {
                    Text("Only one group has paired days. There’s no second group to compare.")
                        .foregroundStyle(.secondary)
                }
                ForEach(data.groups) { group in
                    LabeledContent {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(group.mean.formatted(.number.precision(.fractionLength(1))))
                            Text(group.count == 1 ? "1 paired day" : "\(group.count) paired days")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } label: {
                        Text(group.label)
                    }
                }
            } header: {
                Text("Average " + (outcome == .mood ? "mood" : "daily peak severity"))
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    if health != nil && data.groups.count > 1 {
                        Text("Groups use the middle value of your paired readings. Equal values stay together. The dividing point comes from your own records.")
                    }
                    Text("An association does not show that one factor caused another.")
                }
            }
            Section {
                DisclosureGroup("Review paired days") {
                    ForEach(data.pairs) { pair in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pair.date.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                            Text(outcomeName + " · " + pair.outcome.formatted())
                            Text(factor.title + " · " + data.factorText(for: pair))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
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
            }

            Section("Severity Over Time") {
                if chartPoints.isEmpty {
                    Text("No severity ratings in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    Chart(chartPoints) { point in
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
