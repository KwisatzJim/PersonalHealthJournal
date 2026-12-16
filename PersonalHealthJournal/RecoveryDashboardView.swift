import Charts
import SwiftData
import SwiftUI

struct RecoveryDashboardView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Query private var definitions: [SymptomDefinition]
    @Query private var checkIns: [DailyCheckIn]
    @Query private var observations: [DailySymptomObservation]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @Query private var medications: [Medication]
    @Query private var events: [MedicationEvent]
    @Query(sort: \JournalEvent.timestamp, order: .reverse) private var journalEvents: [JournalEvent]
    @State private var days: Int
    @State private var today = Date.now
    @StateObject private var health = HealthKitService()

    init(initialDays: Int = 30) {
        _days = State(initialValue: initialDays)
    }

    var body: some View {
        let periods = RecoveryPeriods(days: days, endingBefore: today)
        let data = RecoveryDashboard(
            periods: periods, definitions: definitions, checkIns: checkIns, observations: observations,
            episodes: episodes, changes: changes, medicationEvents: events
        )
        List {
            Section {
                Picker("Completed days", selection: $days) {
                    ForEach([7, 30, 90, 180, 365], id: \.self) { span in
                        Text("\(span)").tag(span).accessibilityLabel("\(span) days")
                    }
                }
                .pickerStyle(.segmented)
                LabeledContent("Recent", value: dateText(periods.current))
                LabeledContent("Previous", value: dateText(periods.previous))
            } header: {
                Text("Completed days")
            } footer: {
                Text("Averages use recorded days only. A change is shown only with complete coverage in both periods. Tap a measure to see daily values.")
            }

            Section {
                RecoveryRow(title: "Mental effort difficulty", series: data.mentalEffort, periods: periods,
                            scale: .rating(3, "0 is normal. 3 means you had to stop the activity."))
                symptomRows(data.symptoms.filter { $0.category == "Cognitive" }, periods)
            } header: {
                Label("Cognition", systemImage: "brain.head.profile")
            }

            Section {
                let neuro = data.symptoms.filter { $0.category == "Neurological / Sensory" }
                if neuro.isEmpty { Text("No symptom ratings in either period.").foregroundStyle(.secondary) }
                symptomRows(neuro, periods)
            } header: {
                Label("Neurological and sensory", systemImage: "waveform.path.ecg")
            }

            Section {
                healthRow(.walkingSpeed, periods)
                healthRow(.walkingSteadiness, periods)
                assessmentRecords(periods)
            } header: {
                Label("Mobility", systemImage: "figure.walk")
            } footer: {
                Text("Apple Health readings count on their end date. A multi-day estimate counts once.")
            }

            Section {
                healthRow(.sleep, periods)
            } header: {
                Label("Sleep", systemImage: "bed.double")
            } footer: {
                Text("Each sleep day runs from 6 p.m. the previous evening to 6 p.m. on the displayed date.")
            }

            Section {
                RecoveryRow(title: "Mood", series: data.mood, periods: periods,
                            scale: .rating(5, "1 is very low. 5 is very good."))
                RecoveryRow(title: "Anxiety", series: data.anxiety, periods: periods,
                            scale: .rating(3, "0 is none. 3 is severe."))
                RecoveryRow(title: "Energy", series: data.energy, periods: periods,
                            scale: .rating(5, "1 is very low. 5 is very high."))
            } header: {
                Label("Mood and energy", systemImage: "face.smiling")
            }

            Section {
                RecoveryRow(title: "Impact on normal activities", series: data.functionalImpact, periods: periods,
                            scale: .rating(4, "0 is no impact. 4 means unable to do normal activities."))
            } header: {
                Label("Daily function", systemImage: "checklist")
            }

            medicationSection(data.medicationChanges, periods)

            let other = data.symptoms.filter { !["Cognitive", "Neurological / Sensory"].contains($0.category) }
            if !other.isEmpty {
                Section("Other symptoms") { symptomRows(other, periods) }
            }
        }
        .navigationTitle("Recovery and Function")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { today = .now }
        .onChange(of: scenePhase) { if scenePhase == .active { today = .now } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
    }

    private func dateText(_ range: StatisticsDateRange) -> String {
        let end = range.end.addingTimeInterval(-1)
        let sameYear = Calendar.current.isDate(range.start, equalTo: end, toGranularity: .year)
        let start = sameYear ? range.start.formatted(.dateTime.month().day()) :
            range.start.formatted(date: .abbreviated, time: .omitted)
        return start + " – " + end.formatted(date: .abbreviated, time: .omitted)
    }

    private func symptomRows(_ symptoms: [RecoveryDashboard.Symptom], _ periods: RecoveryPeriods) -> some View {
        ForEach(symptoms) { symptom in
            RecoveryRow(title: symptom.name, series: symptom.series, periods: periods,
                        scale: .rating(3, "Highest daily severity. 0 is a recorded “None” and 3 is severe."))
        }
    }

    private func healthRow(_ metric: HealthComparisonMetric, _ periods: RecoveryPeriods) -> some View {
        RecoveryHealthRow(metric: metric, periods: periods, health: health)
    }

    @ViewBuilder private func assessmentRecords(_ periods: RecoveryPeriods) -> some View {
        let records = journalEvents.filter {
            periods.combined.contains($0.timestamp) && ManualAssessmentKind.matches($0.category)
        }
        if !records.isEmpty {
            DisclosureGroup("Manual assessments (\(records.count))") {
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ManualAssessmentKind(rawValue: record.category)?.label ?? "Assessment").font(.headline)
                        Text(periodLabel(record.timestamp, periods)).font(.caption).foregroundStyle(.secondary)
                        if let notes = record.notes { Text(notes) }
                    }
                }
            }
        }
    }

    private func periodLabel(_ date: Date, _ periods: RecoveryPeriods) -> String {
        let period = periods.current.contains(date) ? "Recent" : "Previous"
        return period + " · " + date.formatted(date: .abbreviated, time: .shortened)
    }

    private func medicationSection(_ events: [MedicationEvent], _ periods: RecoveryPeriods) -> some View {
        Section {
            if events.isEmpty {
                Text("No medication changes logged in either period.").foregroundStyle(.secondary)
            } else {
                ForEach([MedicationEventType.medicationStarted, .medicationStopped, .doseChanged]) { kind in
                    let matches = events.filter { $0.eventType == kind.rawValue }
                    if !matches.isEmpty {
                        let recent = matches.filter { periods.current.contains($0.timestamp) }.count
                        DisclosureGroup {
                            ForEach(matches) { event in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(medications.first { $0.id == event.medicationID }?.name ?? "Archived medication")
                                    Text(periodLabel(event.timestamp, periods)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(kind.label)
                                Text("Recent \(recent) · Previous \(matches.count - recent)").font(.subheadline)
                            }
                        }
                    }
                }
            }
        } header: {
            Label("Medication changes", systemImage: "pills")
        } footer: {
            Text("Counts show logged events only. Missed, late and as-needed doses are excluded.")
        }
    }
}

private struct RecoveryHealthRow: View {
    @Environment(\.scenePhase) private var scenePhase
    let metric: HealthComparisonMetric
    let periods: RecoveryPeriods
    let health: HealthKitService

    @State private var loaded: RecoveryPeriods?
    @State private var data: RecoveryHealth?

    var body: some View {
        let title = metric == .sleep ? "Time asleep" : metric.title
        Group {
            if scenePhase == .active, loaded == periods, let data {
                RecoveryRow(title: title, series: data.series, periods: periods, scale: .health(metric),
                            currentCoverage: data.current, previousCoverage: data.previous)
            } else {
                LabeledContent(title) { ProgressView() }
            }
        }
        .task(id: scenePhase == .active ? periods : nil) {
            loaded = nil
            data = nil
            guard scenePhase == .active else { return }
            let result = await RecoveryHealth.load(periods: periods) { range in
                try await health.recoverySeries(for: metric, in: range)
            }
            guard !Task.isCancelled else { return }
            data = result
            loaded = periods
        }
    }
}

private struct RecoveryRow: View {
    enum Scale {
        case rating(Int, String)
        case health(HealthComparisonMetric)

        func text(_ value: Double) -> String {
            switch self {
            case .rating(let max, _):
                return value.formatted(.number.precision(.fractionLength(1))) + " / \(max)"
            case .health(let metric):
                return metric.format(value)
            }
        }

        var explanation: String {
            switch self {
            case .rating(_, let explanation): explanation
            case .health(.sleep): "Daily time asleep in minutes, including naps."
            case .health(.walkingSpeed): "Daily average walking speed in miles per hour."
            case .health: "Daily average walking steadiness as a percentage."
            }
        }
    }

    let title: String
    let series: RecoverySeries
    let periods: RecoveryPeriods
    let scale: Scale
    var currentCoverage = RecoveryHealth.Coverage.available
    var previousCoverage = RecoveryHealth.Coverage.available

    var body: some View {
        if series.current.isEmpty && series.previous.isEmpty {
            if currentCoverage == previousCoverage {
                LabeledContent(title, value: currentCoverage.emptyLabel).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.headline)
                    LabeledContent("Recent", value: currentCoverage.emptyLabel)
                    LabeledContent("Previous", value: previousCoverage.emptyLabel)
                }
                .font(.subheadline)
            }
        } else {
            DisclosureGroup {
                Text(scale.explanation).font(.footnote).foregroundStyle(.secondary)
                Chart {
                    ForEach(series.previous) { point in
                        PointMark(x: .value("Day", point.date), y: .value(title, point.value))
                            .foregroundStyle(.secondary)
                    }
                    RuleMark(x: .value("Recent period begins", periods.current.start))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                    ForEach(series.current) { point in
                        PointMark(x: .value("Day", point.date), y: .value(title, point.value))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .chartXScale(domain: periods.combined.start...periods.combined.end)
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .frame(height: 150)
                .accessibilityLabel(title + " by day")
                Text("The dashed line marks the start of the recent period. Missing days have no point.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Daily values") {
                    ForEach((series.previous + series.current).reversed()) { point in
                        LabeledContent(point.date.formatted(date: .abbreviated, time: .omitted), value: scale.text(point.value))
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.headline)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 22) {
                            period("Recent", series.currentMean, series.current.count, currentCoverage)
                            period("Previous", series.previousMean, series.previous.count, previousCoverage)
                        }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading) {
                            period("Recent", series.currentMean, series.current.count, currentCoverage)
                            period("Previous", series.previousMean, series.previous.count, previousCoverage)
                        }
                    }
                    if let delta = RecoveryHealth.change(for: series, current: currentCoverage, previous: previousCoverage) {
                        Text(changeText(delta)).font(.footnote.weight(.medium))
                    }
                }.padding(.vertical, 4)
            }
        }
    }

    private func period(_ name: String, _ mean: Double?, _ count: Int, _ coverage: RecoveryHealth.Coverage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(mean.map(scale.text) ?? (coverage == .unavailable ? "Unavailable" : "No data"))
                .monospacedDigit()
            if coverage != .unavailable {
                Text("\(count) of \(periods.days) days").font(.caption).foregroundStyle(.secondary)
            }
            if coverage == .limited { Text("Limited history").font(.caption) }
        }
    }

    private func changeText(_ delta: Double) -> String {
        let unit: String
        let digits: Int
        switch scale {
        case .rating: unit = abs(delta) == 1 ? "point" : "points"; digits = 1
        case .health(.sleep): unit = "min"; digits = 0
        case .health(.walkingSpeed): unit = "mph"; digits = 1
        case .health: unit = abs(delta) == 1 ? "percentage point" : "percentage points"; digits = 1
        }
        let formatted = abs(delta).formatted(.number.precision(.fractionLength(digits)))
        guard formatted != 0.0.formatted(.number.precision(.fractionLength(digits))) else {
            return "No change at displayed precision"
        }
        return (delta > 0 ? "Up " : "Down ") + formatted + " " + unit
    }
}
