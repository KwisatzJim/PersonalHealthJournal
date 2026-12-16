import SwiftData
import SwiftUI

struct ReportsView: View {
    var body: some View {
        List {
            Section {
                NavigationLink {
                    AppointmentPreparationView()
                } label: {
                    Label("Appointment Preparation", systemImage: "list.clipboard")
                }
            }

            Section("Analyze") {
                NavigationLink {
                    AskAboutMyDataView()
                } label: {
                    Label("Ask About My Data", systemImage: "questionmark.bubble")
                }

                NavigationLink {
                    AIAnalysisView()
                } label: {
                    Label("Analyze My Data", systemImage: "sparkles")
                }
            }

            Section("Available Reports") {
                NavigationLink {
                    LabResultsView()
                } label: {
                    Label("Laboratory Results", systemImage: "testtube.2")
                }

                NavigationLink {
                    PsychiatryReportView()
                } label: {
                    Label("Psychiatry Report", systemImage: "brain.head.profile")
                }

                NavigationLink {
                    PCPReportView()
                } label: {
                    Label("Primary Care Report", systemImage: "stethoscope")
                }

                NavigationLink {
                    SymptomReportView()
                } label: {
                    Label("Symptom Report", systemImage: "waveform.path.ecg")
                }

                NavigationLink {
                    LifeEventsReportView()
                } label: {
                    Label(ReportType.lifeEvents.title, systemImage: "calendar.badge.clock")
                }

                NavigationLink {
                    CompleteReportView()
                } label: {
                    Label("Complete Report", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .navigationTitle("Reports")
    }
}

enum ReportPeriod: String, CaseIterable, Identifiable {
    case last30Days
    case last90Days
    case all
    case sinceLastAppointment
    case custom

    var id: Self { self }

    var label: String {
        switch self {
        case .last30Days: "Last 30 Days"
        case .last90Days: "Last 90 Days"
        case .all: "All"
        case .sinceLastAppointment: "Since Last Appointment"
        case .custom: "Custom"
        }
    }
}

struct PsychiatryReportView: View {
    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptomDefinitions: [SymptomDefinition]
    @Query private var dailySymptoms: [DailySymptomObservation]
    @Query private var symptomEpisodes: [SymptomEpisode]
    @Query private var symptomChanges: [SymptomChange]
    @Query private var medications: [Medication]
    @Query private var medicationEvents: [MedicationEvent]
    @Query private var journalEvents: [JournalEvent]
    @Query private var reportMarkers: [PatientReportMarker]

    @AppStorage("psychiatryLastAppointment") private var lastAppointmentTime = 0.0
    @StateObject private var healthKit = HealthKitService()
    @State private var period = ReportPeriod.last30Days
    @State private var customStart = Calendar.autoupdatingCurrent.date(
        byAdding: .day, value: -29, to: Calendar.autoupdatingCurrent.startOfDay(for: .now)
    )!
    @State private var customEnd = Date.now
    @Environment(\.scenePhase) private var scenePhase
    @State private var healthSnapshot: HealthKitSnapshot?
    @State private var isLoadingHealth = false
    @State private var aiNarrative: String?

    var body: some View {
        List {
            dateRangeSection
            ReportNarrativeSection(report: report, dateRange: reportDateRangeText, narrative: $aiNarrative)
            atAGlanceSection
            mentalStateSection
            functioningSection
            cognitionSection
            healthSection
            medicationSection
            markedObservationsSection
            exportSection
        }
        .navigationTitle("Psychiatry Report")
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

    private var dateRangeSection: some View {
        Section {
            Picker("Report Period", selection: $period) {
                ForEach(ReportPeriod.allCases) { option in
                    Text(option.label).tag(option)
                }
            }

            if period == .sinceLastAppointment {
                DatePicker(
                    "Last Appointment",
                    selection: lastAppointmentBinding,
                    in: ...Date.now,
                    displayedComponents: .date
                )
            } else if period == .custom {
                DatePicker("Start", selection: $customStart, in: ...customEnd, displayedComponents: .date)
                DatePicker("End", selection: $customEnd, in: customStart...Date.now, displayedComponents: .date)
            }

            LabeledContent(
                "Included Dates",
                value: "\(dateRange.start.formatted(date: .abbreviated, time: .omitted)) – \(inclusiveEnd.formatted(date: .abbreviated, time: .omitted))"
            )
        } header: {
            Text("Report Range")
        } footer: {
            Text("This is an on-screen preview generated locally from recorded data. Nothing is shared.")
        }
    }

    private var atAGlanceSection: some View {
        Section("At a Glance") {
            ForEach(report.coverage.filter { $0.id != "symptoms" }) { coverage in
                LabeledContent(
                    coverage.label,
                    value: "\(coverage.recordedDays) / \(coverage.expectedDays) days"
                )
            }

            if let mood = report.metrics.first(where: { $0.id == "mood" }) {
                LabeledContent("Average Mood", value: metricText(mood))
            }
        }
    }

    private var mentalStateSection: some View {
        Section("Mood and Mental State") {
            ForEach(report.metrics.filter { !["mood", "functioning", "mentalEffort"].contains($0.id) }) { metric in
                LabeledContent(metric.label, value: metricText(metric))
            }
        }
    }

    private var functioningSection: some View {
        Section("Functioning") {
            if let functioning = report.metrics.first(where: { $0.id == "functioning" }) {
                LabeledContent(functioning.label, value: metricText(functioning))
            }
            if let effort = report.metrics.first(where: { $0.id == "mentalEffort" }) {
                LabeledContent(effort.label, value: metricText(effort))
            }
        }
    }

    private var cognitionSection: some View {
        Section("Cognitive Symptoms") {
            if report.symptoms.isEmpty {
                Text("No cognitive symptoms were recorded in this period.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.symptoms.prefix(5)) { symptom in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(symptom.name)
                        Text("\(dayText(symptom.daysReported)) · average severity \(averageText(symptom.severity))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var healthSection: some View {
        Section {
            if isLoadingHealth {
                ProgressView("Loading authorized Apple Health summaries…")
            } else if report.healthKitSummaries.isEmpty {
                Text("No authorized sleep or State of Mind summary is available for this period.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.healthKitSummaries) { summary in
                    LabeledContent(summary.label, value: summary.value)
                }
            }
        } header: {
            Text("Apple Health")
        } footer: {
            Text("Apple Health information is summarized and remains separate from your local check-ins.")
        }
    }

    private var medicationSection: some View {
        Section("Medication Events") {
            let events = report.notableEvents.filter { $0.category == "Medication" }
            if events.isEmpty {
                Text("No medication events were recorded in this period.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(events.prefix(8)) { event in
                    eventRow(event)
                }
            }
        }
    }

    private var markedObservationsSection: some View {
        Section("Patient-Marked Observations") {
            if report.patientMarkedObservations.isEmpty {
                Text("No observations were marked for this report period.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.patientMarkedObservations.prefix(8)) { observation in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(observation.date.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(observation.text)
                        Text(observation.source)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var exportSection: some View {
        Section {
            ReportPDFExportButton(document: .from(
                report: report, dateRange: reportDateRangeText, aiNarrative: aiNarrative
            ))
        } footer: {
            Text("The PDF is generated locally, then opened in Apple's Share Sheet.")
        }
    }

    private var source: ReportSourceData {
        ReportSourceData(
            checkIns: checkIns,
            symptomDefinitions: symptomDefinitions,
            dailySymptoms: dailySymptoms,
            symptomEpisodes: symptomEpisodes,
            symptomChanges: symptomChanges,
            medications: medications,
            medicationEvents: medicationEvents,
            journalEvents: journalEvents,
            reportMarkers: reportMarkers
        )
    }

    private var report: ReportData {
        ReportDataEngine.generate(
            type: .psychiatry,
            dateRange: dateRange,
            source: source,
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
        case .last30Days:
            return StatisticsDateRange.thirtyDays(endingOn: Date.now)
        case .last90Days:
            return StatisticsDateRange.ninetyDays(endingOn: Date.now)
        case .sinceLastAppointment:
            return StatisticsDateRange(
                start: calendar.startOfDay(for: lastAppointmentDate),
                end: calendar.dateInterval(of: .day, for: .now)!.end
            )
        case .custom:
            return StatisticsDateRange(
                start: calendar.startOfDay(for: customStart),
                end: calendar.dateInterval(of: .day, for: customEnd)!.end
            )
        }
    }

    private var inclusiveEnd: Date { dateRange.end.addingTimeInterval(-1) }
    private var reportDateRangeText: String {
        "\(dateRange.start.formatted(date: .abbreviated, time: .omitted)) - \(inclusiveEnd.formatted(date: .abbreviated, time: .omitted))"
    }
    private var lastAppointmentDate: Date {
        lastAppointmentTime == 0
            ? Calendar.autoupdatingCurrent.date(byAdding: .day, value: -30, to: .now)!
            : Date(timeIntervalSince1970: lastAppointmentTime)
    }

    private var lastAppointmentBinding: Binding<Date> {
        Binding(get: { lastAppointmentDate }, set: { lastAppointmentTime = $0.timeIntervalSince1970 })
    }

    private func metricText(_ metric: ReportMetric) -> String {
        guard let mean = metric.summary.mean else { return "No data" }
        return "\(mean.formatted(.number.precision(.fractionLength(1)))) average · \(metric.summary.count) entries"
    }

    private func averageText(_ summary: NumericSummary) -> String {
        summary.mean?.formatted(.number.precision(.fractionLength(1))) ?? "not available"
    }

    private func dayText(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }

    private func eventRow(_ event: ReportEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(event.title)
            Text(event.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let detail = event.detail { Text(detail).font(.subheadline) }
        }
    }
}
