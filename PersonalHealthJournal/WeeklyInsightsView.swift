import SwiftData
import SwiftUI

struct WeeklyInsightsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Query private var definitions: [SymptomDefinition]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @Query private var checkIns: [DailyCheckIn]
    @Query private var observations: [DailySymptomObservation]
    @Query private var medicationEvents: [MedicationEvent]
    @Query private var medications: [Medication]
    @StateObject private var health = HealthKitService()
    @State private var today = Date.now
    @State private var previous = false
    @State private var readings: WeeklyHealth?
    @State private var priorReadings: WeeklyHealth?
    @State private var loadedRange: StatisticsDateRange?
    let expanded: Bool

    init(expanded: Bool = false) {
        self.expanded = expanded
    }

    var body: some View {
        let weeks = WeeklyInsights.weeks(endingBefore: today)
        let range = previous ? weeks.previous : weeks.current
        let week = WeeklyInsights(
            range: range, definitions: definitions, episodes: episodes, changes: changes,
            checkIns: checkIns, observations: observations, medicationEvents: medicationEvents
        )
        let metrics = loadedRange == range && scenePhase == .active ? readings?.metrics ?? [] : []
        Group {
            if expanded {
                details(week, metrics: metrics)
            } else {
                NavigationLink {
                    WeeklyInsightsView(expanded: true)
                } label: {
                    card(week, metrics: metrics)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Review this week’s records or choose the preceding week.")
            }
        }
        .onAppear { today = .now }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .onChange(of: scenePhase) {
            if scenePhase == .active { today = .now }
        }
        .task(id: scenePhase == .active ? range : nil) {
            loadedRange = nil
            priorReadings = nil
            guard scenePhase == .active else { return }
            let values = await health.weeklyHealth(in: range)
            guard !Task.isCancelled else { return }
            readings = values
            loadedRange = range
            if expanded && !previous && values.metrics.contains(where: { !$0.limited && $0.days.count == 7 }) {
                let prior = await health.weeklyHealth(in: weeks.previous)
                if !Task.isCancelled { priorReadings = prior }
            }
        }
    }

    private func dates(_ range: StatisticsDateRange) -> String {
        range.start.formatted(.dateTime.month().day()) + " – " +
            range.end.addingTimeInterval(-1).formatted(.dateTime.month().day().year())
    }

    private func card(_ week: WeeklyInsights, metrics: [WeeklyHealth.Metric]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Personal Health Insights", systemImage: "chart.bar.xaxis")
                    .font(.headline)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
            }
            Text(dates(week.range)).font(.subheadline).foregroundStyle(.secondary)
            if week.symptoms.isEmpty && week.mentalEffort.isEmpty && week.medicationChanges.isEmpty && metrics.isEmpty {
                if loadedRange != week.range {
                    ProgressView("Checking available readings…")
                } else {
                    Text("No weekly insights available for these dates. Today’s logs will count tomorrow.")
                        .foregroundStyle(.secondary)
                }
            } else {
                if let first = week.symptoms.first {
                    Text("Symptoms logged on \(dayCount(week.symptomDays))").font(.subheadline.bold())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(first.name + " · " + dayCount(first.days))
                        Text(severityText(first)).foregroundStyle(.secondary)
                    }
                }
                if !week.mentalEffort.isEmpty { Text(effortText(week)) }
                if !week.medicationChanges.isEmpty { Text(medicationText(week)) }
                ForEach(metrics) { metric in
                    Text(metric.label + " · " + metricText(metric))
                }
            }
            Text("Review weekly records").font(.subheadline.weight(.medium)).foregroundStyle(.tint)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
    }

    private func details(_ week: WeeklyInsights, metrics: [WeeklyHealth.Metric]) -> some View {
        List {
            Section {
                Picker("Week", selection: $previous) {
                    Text("Last 7 days").tag(false)
                    Text("Previous 7 days").tag(true)
                }
                .pickerStyle(.segmented)
                Text(dates(week.range)).font(.headline)
            } footer: {
                Text("Only completed days are included. A day without an entry tells us nothing about how you felt.")
            }

            Section {
                if week.symptoms.isEmpty { Text("No symptoms logged").foregroundStyle(.secondary) }
                ForEach(week.symptoms) { symptom in
                    NavigationLink {
                        List(symptom.entries) { entry in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.timestampText).font(.subheadline).foregroundStyle(.secondary)
                                Text(entry.severityText).font(.headline)
                                if let notes = entry.notes { Text(notes) }
                            }
                        }
                        .navigationTitle(symptom.name)
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(symptom.name).font(.headline)
                            Text(dayCount(symptom.days) + " · " + severityText(symptom)).font(.subheadline)
                            Text(symptom.entries.count == 1 ? "1 entry" : "\(symptom.entries.count) entries")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Symptoms logged on \(dayCount(week.symptomDays))")
            } footer: {
                Text("Average severity includes each recorded rating. Mild is 1, moderate is 2 and severe is 3. Repeat entries count once toward the day total.")
            }

            Section("Mental effort") {
                if week.mentalEffort.isEmpty {
                    Text("No mental effort ratings").foregroundStyle(.secondary)
                } else {
                    NavigationLink(effortText(week)) {
                        List(week.mentalEffort, id: \.id) { record in
                            let label = RatingOptions.mentalEffortTolerance.first { $0.value == record.mentalEffortTolerance }?.label
                            LabeledContent(record.entryDate.formatted(date: .abbreviated, time: .omitted),
                                           value: label ?? "Unrated")
                        }
                        .navigationTitle("Mental effort")
                    }
                }
            }

            Section {
                if week.medicationChanges.isEmpty {
                    Text("No medication changes logged").foregroundStyle(.secondary)
                } else {
                    NavigationLink(medicationText(week)) {
                        List(week.medicationChanges, id: \.id) { event in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(medications.first { $0.id == event.medicationID }?.name ?? "Archived medication")
                                    .font(.headline)
                                Text(MedicationEventType.label(for: event.eventType))
                                Text(event.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline).foregroundStyle(.secondary)
                                if let notes = event.notes { Text(notes) }
                            }
                        }
                        .navigationTitle("Medication changes")
                    }
                }
            } header: {
                Text("Medication changes")
            } footer: {
                Text("Includes logged starts, stops and dose changes.")
            }

            Section {
                if loadedRange != week.range {
                    ProgressView("Checking available readings…")
                } else if health.historyUnavailable && metrics.isEmpty {
                    Text(health.historyWarning).foregroundStyle(.secondary)
                } else if metrics.isEmpty {
                    Text("No sleep or resting heart rate readings available.").foregroundStyle(.secondary)
                }
                ForEach(metrics) { metric in
                    NavigationLink {
                        List(metric.days) { day in
                            LabeledContent(day.date.formatted(date: .abbreviated, time: .omitted), value: day.value)
                        }
                        .navigationTitle(metric.label)
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(metric.label).font(.headline)
                            Text(metricText(metric))
                            if !previous, let prior = metric.comparablePrevious(in: priorReadings) {
                                Text("Previous 7 days · " + prior.value).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("Apple Health")
            } footer: {
                Text("Averages use recorded days only. Previous averages appear when both weeks have all seven days and no history limits.")
            }
        }
        .navigationTitle("Personal Health Insights")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func dayCount(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(count) days"
    }

    private func severityText(_ symptom: WeeklyInsights.Symptom) -> String {
        guard let mean = symptom.averageSeverity else { return "Severity unavailable" }
        let number = mean.formatted(.number.precision(.fractionLength(1)))
        let count = symptom.ratingCount
        let ratings = count == 1 ? "1 rating" : "\(count) ratings"
        return "Average severity " + number + "/3 · " + ratings
    }

    private func effortText(_ week: WeeklyInsights) -> String {
        let count = week.mentalEffort.count
        let ratings = count == 1 ? "1 rating" : "\(count) ratings"
        return "Mental effort · \(ratings)\nSignificant difficulty or stopped on \(dayCount(week.difficultDays))"
    }

    private func medicationText(_ week: WeeklyInsights) -> String {
        let count = week.medicationChanges.count
        return count == 1 ? "1 medication change logged" : "\(count) medication changes logged"
    }

    private func metricText(_ metric: WeeklyHealth.Metric) -> String {
        metric.value + " · " + dayCount(metric.days.count) + (metric.limited ? " (partial history)" : "")
    }
}

extension WeeklyHealth.Metric {
    func comparablePrevious(in previous: WeeklyHealth?) -> WeeklyHealth.Metric? {
        guard !limited, days.count == 7 else { return nil }
        return previous?.metrics.first { $0.id == id && !$0.limited && $0.days.count == 7 }
    }
}
