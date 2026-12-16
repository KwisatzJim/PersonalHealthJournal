import SwiftData
import SwiftUI

/// This path reads structured records directly. It never constructs an AI request.
struct JournalAnswerView: View {
    let question: String
    let plan: JournalQuestionPlan

    @Query private var definitions: [SymptomDefinition]
    @Query private var checkIns: [DailyCheckIn]
    @Query private var observations: [DailySymptomObservation]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @Query(sort: \MedicationEvent.timestamp, order: .reverse) private var events: [MedicationEvent]
    @Query private var medications: [Medication]
    @State private var anchorID: UUID?

    private var anchors: [MedicationEvent] {
        events.filter {
            ["medicationStarted", "medicationStopped", "doseChanged"].contains($0.eventType) && $0.timestamp <= .now
        }
    }

    var body: some View {
        let anchor = anchors.first { $0.id == anchorID }
        List {
            Section("Question") {
                Text(question)
                Label("Calculated on this iPhone", systemImage: "iphone")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if plan.intent == .medicationChange {
                Section {
                    if anchors.isEmpty {
                        Text("No medication starts, stops or dose changes have been logged.")
                    } else {
                        Picker("Medication change", selection: $anchorID) {
                            Text("Choose an event").tag(UUID?.none)
                            ForEach(anchors) { event in
                                Text(eventLabel(event)).tag(Optional(event.id))
                            }
                        }
                        .pickerStyle(.navigationLink)
                        if let anchor {
                            DisclosureGroup("Selected event") {
                                Text(eventLabel(anchor))
                                if let notes = anchor.notes { Text(notes) }
                            }
                        }
                    }
                } footer: {
                    Text("Choose the event you mean. The journal does not infer whether a dose went up or down. The event day and today are excluded.")
                }
            }
            if case .measureChange(.sleep) = plan.intent, let range = plan.range {
                SleepQuestionSections(range: range)
            } else if plan.intent != .medicationChange || anchor != nil {
                let answer = JournalAnswer.calculate(
                    plan: plan, definitions: definitions, checkIns: checkIns, observations: observations,
                    episodes: episodes, changes: changes, anchor: anchor
                )
                JournalAnswerSections(answer: answer)
            }
        }
        .navigationTitle("Journal Answer")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func eventLabel(_ event: MedicationEvent) -> String {
        let name = medications.first { $0.id == event.medicationID }?.name ?? "Archived medication"
        return name + " · " + MedicationEventType.label(for: event.eventType) + " · " +
            event.timestamp.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct JournalAnswerSections: View {
    let answer: JournalAnswer

    var body: some View {
        Section {
            Text(answer.summary).font(.headline)
            Text(answer.period).font(.subheadline).foregroundStyle(.secondary)
        } header: {
            Text("Answer")
        } footer: {
            Text("Dates reflect recorded observations. Missing entries do not mean you were symptom-free. These results cannot establish a cause or diagnosis.")
        }
        ForEach(answer.findings) { finding in
            Section {
                Text(finding.detail)
                if !finding.evidence.isEmpty {
                    NavigationLink {
                        JournalEvidenceView(finding: finding)
                    } label: {
                        Label("Supporting records (\(finding.evidence.count))", systemImage: "list.bullet.rectangle")
                    }
                }
            } header: {
                Text(finding.title)
            }
        }
    }
}

private struct JournalEvidenceView: View {
    let finding: JournalAnswer.Finding

    var body: some View {
        List {
            Section {
                ForEach(finding.evidence) { record in
                    VStack(alignment: .leading, spacing: 5) {
                        if !record.id.hasPrefix("sleep-") {
                            let timed = record.id.hasPrefix("log-") || record.id.hasPrefix("update-")
                            Text(record.date.formatted(date: .abbreviated, time: timed ? .shortened : .omitted))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text(record.title).font(.headline)
                        Text(record.detail).font(.subheadline)
                        if let notes = record.notes, !notes.isEmpty {
                            DisclosureGroup("Record notes") { Text(notes).textSelection(.enabled) }
                        }
                    }
                }
            } header: {
                Text(finding.title)
            }
        }
        .navigationTitle("Supporting Records")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SleepQuestionSections: View {
    let range: StatisticsDateRange
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var service = HealthKitService()
    @State private var answer: JournalAnswer?
    @State private var loadedRange: StatisticsDateRange?

    var body: some View {
        Group {
            if scenePhase == .active, loadedRange == range, let answer {
                JournalAnswerSections(answer: answer)
            } else {
                ProgressView("Reading available sleep data…")
            }
        }
        .task(id: scenePhase == .active ? range : nil) {
            answer = nil
            loadedRange = nil
            guard scenePhase == .active else { return }
            let result = await SleepQuestionAnswer.load(range: range) { period in
                try await service.recoverySeries(for: .sleep, in: period)
            }
            guard !Task.isCancelled else { return }
            answer = result
            loadedRange = range
        }
    }
}

enum SleepQuestionAnswer {
    @MainActor
    static func load(
        range: StatisticsDateRange, now: Date = .now, calendar: Calendar = .autoupdatingCurrent,
        read: (StatisticsDateRange) async throws -> HealthComparisonSeries
    ) async -> JournalAnswer {
        let previous = range.previousPeriod(calendar: calendar)
        let currentData = try? await read(range)
        let previousData = Task.isCancelled ? nil : try? await read(previous)
        let unfinished = SleepHistory.window(for: range, calendar: calendar).end > now
        let count = range.dayCount(calendar: calendar)
        func result(_ name: String, _ dates: StatisticsDateRange, _ data: HealthComparisonSeries?) -> (JournalAnswer.Finding, Double?) {
            let values = (data?.values ?? [:]).filter {
                dates.contains($0.key) && $0.value.isFinite && $0.value > 0 && $0.value <= 48 * 60
            }.sorted { $0.key > $1.key }
            let evidence = values.map { day, minutes in
                JournalAnswer.Evidence(
                    id: "sleep-\(day.timeIntervalSince1970)", date: day,
                    title: day.formatted(date: .abbreviated, time: .omitted),
                    detail: "Apple Health · " + HealthComparisonMetric.sleep.format(minutes), notes: nil
                )
            }
            let average = values.isEmpty ? nil : values.reduce(0.0) { $0 + $1.value } / Double(values.count)
            var detail = average.map { HealthComparisonMetric.sleep.format($0) + " average" }
                ?? (data == nil ? "Sleep data unavailable" : "No sleep readings")
            if let data {
                detail += " · \(values.count) of \(count) days recorded"
                if data.limited { detail += " · Limited history" }
            }
            let complete = data?.limited == false && values.count == count
            return (.init(id: name, title: name + " · " + dates.reportDatesText, detail: detail, evidence: evidence),
                    complete ? average : nil)
        }
        let (recent, currentMean) = result("Selected", range, currentData)
        let (older, priorMean) = result("Previous", previous, previousData)
        let summary: String
        if unfinished {
            summary = "Today’s sleep day is still in progress. The averages are provisional."
        } else if let currentMean, let priorMean {
            let difference = Int((currentMean - priorMean).rounded())
            summary = difference == 0 ? "Average sleep duration was unchanged to the nearest minute." :
                "Average sleep duration was \(abs(difference)) min " + (difference > 0 ? "longer." : "shorter.")
        } else {
            summary = "There isn’t complete sleep coverage for both periods."
        }
        return JournalAnswer(summary: summary,
            period: "Sleep days run from 6 p.m. to 6 p.m. Duration alone cannot show sleep quality.",
            findings: [recent, older])
    }
}
