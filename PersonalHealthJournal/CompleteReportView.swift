import SwiftData
import SwiftUI

struct CompleteReportView: View {
    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptomDefinitions: [SymptomDefinition]
    @Query private var dailySymptoms: [DailySymptomObservation]
    @Query private var symptomEpisodes: [SymptomEpisode]
    @Query private var symptomChanges: [SymptomChange]
    @Query private var medications: [Medication]
    @Query private var medicationEvents: [MedicationEvent]
    @Query private var journalEvents: [JournalEvent]
    @Query private var reportMarkers: [PatientReportMarker]

    @StateObject private var healthKit = HealthKitService()
    @State private var period = ReportPeriod.last30Days
    @State private var customStart = Calendar.autoupdatingCurrent.date(
        byAdding: .day, value: -29, to: Calendar.autoupdatingCurrent.startOfDay(for: .now)
    )!
    @State private var customEnd = Date.now
    @State private var includeJournalExcerpts = false
    @State private var includeLifeEvents = false
    @State private var includeDetailedAppendix = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var healthSnapshot: HealthKitSnapshot?
    @State private var isLoadingHealth = false
    @State private var aiNarrative: String?
    @State private var labs = LabSelection()

    var body: some View {
        List {
            rangeSection
            optionsSection
            ReportNarrativeSection(report: report, dateRange: reportDateRangeText, narrative: $aiNarrative)
            overviewSection
            mentalHealthSection
            physicalHealthSection
            functioningSection
            healthSection
            ReportLabsSection(range: dateRange, selection: $labs)
            medicationSection
            markedObservationsSection
            if includeJournalExcerpts { journalSection }
            if includeLifeEvents { lifeEventsSection }
            if includeDetailedAppendix { appendixSection }
            exportSection
        }
        .navigationTitle("Complete Report")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase == .active ? dateRange : nil) {
            healthSnapshot = nil
            guard scenePhase == .active else { return }
            isLoadingHealth = true
            let snapshot = await healthKit.reportSnapshot(in: dateRange)
            guard !Task.isCancelled else { return }
            healthSnapshot = snapshot
            isLoadingHealth = false
        }
        .onChange(of: dateRange) { _, _ in aiNarrative = nil }
    }

    private var rangeSection: some View {
        Section {
            Picker("Report Period", selection: $period) {
                ForEach(ReportPeriod.allCases.filter { $0 != .sinceLastAppointment }) { option in
                    Text(option.label).tag(option)
                }
            }
            if period == .custom {
                DatePicker("Start", selection: $customStart, in: ...customEnd, displayedComponents: .date)
                DatePicker("End", selection: $customEnd, in: customStart...Date.now, displayedComponents: .date)
            }
            LabeledContent("Included Dates", value: dateRangeText)
        } header: {
            Text("Report Range")
        } footer: {
            Text("This compact preview is generated locally. Nothing is shared.")
        }
    }

    private var optionsSection: some View {
        Section {
            Toggle("Journal Excerpts", isOn: $includeJournalExcerpts)
            Toggle("Life Events", isOn: $includeLifeEvents)
            Toggle("Detailed Appendix", isOn: $includeDetailedAppendix)
        } header: {
            Text("Optional Sections")
        } footer: {
            Text("Optional sections are off by default to keep the complete report concise.")
        }
    }

    private var overviewSection: some View {
        Section("Overview") {
            ForEach(report.coverage.filter { ["checkIns", "symptoms"].contains($0.id) }) { item in
                LabeledContent(item.label, value: "\(item.recordedDays) / \(item.expectedDays) days")
            }
            if let mood = metric("mood") { LabeledContent("Average Mood", value: metricText(mood)) }
        }
    }

    private var mentalHealthSection: some View {
        Section("Mental Health") {
            ForEach(report.metrics.filter { ["anxiety", "energy", "irritability", "motivation", "mentalEffort"].contains($0.id) }) { item in
                LabeledContent(item.label, value: metricText(item))
            }
        }
    }

    private var physicalHealthSection: some View {
        Section("Most Frequent Symptoms") {
            if report.symptoms.isEmpty {
                Text("No symptoms were recorded in this period.").foregroundStyle(.secondary)
            } else {
                ForEach(report.symptoms.prefix(6)) { symptom in
                    VStack(alignment: .leading, spacing: 3) {
                        LabeledContent(symptom.name, value: dayText(symptom.daysReported))
                        Text("\(symptom.category) · average severity \(averageText(symptom.severity))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var functioningSection: some View {
        Section("Functioning") {
            if let item = metric("functioning") { LabeledContent(item.label, value: metricText(item)) }
            if let item = metric("mentalEffort") { LabeledContent(item.label, value: metricText(item)) }
        }
    }

    private var healthSection: some View {
        Section("Apple Health Summaries") {
            if isLoadingHealth {
                ProgressView("Loading authorized summaries…")
            } else if report.healthKitSummaries.isEmpty {
                Text("No authorized Apple Health summary is available for this period.").foregroundStyle(.secondary)
            } else {
                ForEach(report.healthKitSummaries) { item in
                    LabeledContent(item.label, value: item.value)
                }
            }
        }
    }

    private var medicationSection: some View {
        Section("Medication Events") {
            let events = report.notableEvents.filter { $0.category == "Medication" }
            if events.isEmpty {
                Text("No medication events were recorded in this period.").foregroundStyle(.secondary)
            } else {
                ForEach(events.prefix(6)) { event in eventRow(event) }
            }
        }
    }

    private var markedObservationsSection: some View {
        Section("Patient-Marked Observations") {
            if report.patientMarkedObservations.isEmpty {
                Text("No observations were marked for this period.").foregroundStyle(.secondary)
            } else {
                ForEach(report.patientMarkedObservations.prefix(6)) { observation in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(observation.date.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(observation.text)
                        Text(observation.source).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var journalSection: some View {
        Section("Journal Excerpts") {
            let excerpts = journalExcerpts
            if excerpts.isEmpty {
                Text("No Daily Check-In notes were recorded in this period.").foregroundStyle(.secondary)
            } else {
                ForEach(excerpts) { checkIn in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(checkIn.entryDate.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(meaningful(checkIn.notes) ?? "")
                            .lineLimit(4)
                    }
                }
            }
        }
    }

    private var lifeEventsSection: some View {
        Section("Life Events") {
            let events = report.notableEvents.filter { $0.category == "Life Event" }
            if events.isEmpty {
                Text("No life events were recorded in this period.").foregroundStyle(.secondary)
            } else {
                ForEach(events.prefix(8)) { event in eventRow(event) }
            }
        }
    }

    private var appendixSection: some View {
        Section {
            if report.symptoms.isEmpty && report.notableEvents.isEmpty {
                Text("No additional detail is available for this period.").foregroundStyle(.secondary)
            } else {
                ForEach(report.symptoms) { symptom in
                    LabeledContent(
                        symptom.name,
                        value: "\(dayText(symptom.daysReported)) · n=\(symptom.severity.count) · range \(rangeText(symptom.severity))"
                    )
                }
                ForEach(report.notableEvents) { event in eventRow(event) }
            }
        } header: {
            Text("Detailed Appendix")
        } footer: {
            Text("The appendix adds symptom sample sizes, severity ranges, and the full event list for the selected period.")
        }
    }

    private var exportSection: some View {
        Section {
            ReportPDFExportButton(document: .from(
                report: report,
                dateRange: reportDateRangeText,
                aiNarrative: aiNarrative,
                journalExcerpts: includeJournalExcerpts ? pdfJournalExcerpts : [],
                includeLifeEvents: includeLifeEvents,
                includeDetailedAppendix: includeDetailedAppendix
            ).addingLabs(labs.results(in: dateRange)))
        } footer: {
            Text("The PDF includes the options selected above and opens in Apple's Share Sheet.")
        }
    }

    private var report: ReportData {
        ReportDataEngine.generate(
            type: .complete,
            dateRange: dateRange,
            source: ReportSourceData(
                checkIns: checkIns,
                symptomDefinitions: symptomDefinitions,
                dailySymptoms: dailySymptoms,
                symptomEpisodes: symptomEpisodes,
                symptomChanges: symptomChanges,
                medications: medications,
                medicationEvents: medicationEvents,
                journalEvents: journalEvents,
                reportMarkers: reportMarkers
            ),
            authorizedHealthKitSnapshot: scenePhase == .active ? healthSnapshot : nil
        )
    }

    private var dateRange: StatisticsDateRange {
        let calendar = Calendar.autoupdatingCurrent
        switch period {
        case .all:
            return .allHistory(
                checkIns: checkIns, symptomEpisodes: symptomEpisodes,
                medicationEvents: medicationEvents, journalEvents: journalEvents
            )
        case .last30Days, .sinceLastAppointment:
            return .thirtyDays(endingOn: .now)
        case .last90Days:
            return .ninetyDays(endingOn: .now)
        case .custom:
            return StatisticsDateRange(
                start: calendar.startOfDay(for: customStart),
                end: calendar.dateInterval(of: .day, for: customEnd)!.end
            )
        }
    }

    private var dateRangeText: String {
        "\(dateRange.start.formatted(date: .abbreviated, time: .omitted)) – \(dateRange.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted))"
    }
    private var reportDateRangeText: String {
        "\(dateRange.start.formatted(date: .abbreviated, time: .omitted)) - \(dateRange.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted))"
    }
    private var journalExcerpts: ArraySlice<DailyCheckIn> {
        let range = dateRange
        return checkIns
            .filter { range.contains($0.entryDate) && meaningful($0.notes) != nil }
            .sorted { $0.entryDate < $1.entryDate }
            .prefix(8)
    }
    private var pdfJournalExcerpts: [ReportPDFItem] {
        journalExcerpts.map { ReportPDFItem(
                title: $0.entryDate.formatted(date: .abbreviated, time: .omitted),
                detail: meaningful($0.notes)
            ) }
    }
    private func metric(_ id: String) -> ReportMetric? { report.metrics.first { $0.id == id } }
    private func metricText(_ item: ReportMetric) -> String {
        guard let mean = item.summary.mean else { return "No data" }
        return "\(mean.formatted(.number.precision(.fractionLength(1)))) average · \(item.summary.count) entries"
    }
    private func averageText(_ summary: NumericSummary) -> String {
        summary.mean?.formatted(.number.precision(.fractionLength(1))) ?? "not available"
    }
    private func rangeText(_ summary: NumericSummary) -> String {
        guard let minimum = summary.minimum, let maximum = summary.maximum else { return "n/a" }
        return "\(minimum.formatted(.number.precision(.fractionLength(0...1))))–\(maximum.formatted(.number.precision(.fractionLength(0...1))))"
    }
    private func dayText(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }
    private func meaningful(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
    private func eventRow(_ event: ReportEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(event.title)
            Text(event.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
            if let detail = event.detail { Text(detail).font(.subheadline) }
        }
    }
}
