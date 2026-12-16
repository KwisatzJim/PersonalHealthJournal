import SwiftData
import SwiftUI

struct PCPReportView: View {
    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptomDefinitions: [SymptomDefinition]
    @Query private var dailySymptoms: [DailySymptomObservation]
    @Query private var symptomEpisodes: [SymptomEpisode]
    @Query private var symptomChanges: [SymptomChange]
    @Query private var medications: [Medication]
    @Query private var medicationEvents: [MedicationEvent]
    @Query private var journalEvents: [JournalEvent]
    @Query private var reportMarkers: [PatientReportMarker]

    @AppStorage("pcpLastAppointment") private var lastAppointmentTime = 0.0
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
    @State private var labs = LabSelection()

    var body: some View {
        List {
            dateRangeSection
            ReportNarrativeSection(report: report, dateRange: reportDateRangeText, narrative: $aiNarrative)
            atAGlanceSection
            symptomSection
            functioningSection
            healthSection
            ReportLabsSection(range: dateRange, selection: $labs)
            medicationSection
            markedObservationsSection
            exportSection
        }
        .navigationTitle("Primary Care Report")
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
            Text("This concise preview is generated locally. Nothing is shared.")
        }
    }

    private var atAGlanceSection: some View {
        Section("At a Glance") {
            ForEach(report.coverage.filter { ["checkIns", "symptoms"].contains($0.id) }) { coverage in
                LabeledContent(
                    coverage.label,
                    value: "\(coverage.recordedDays) / \(coverage.expectedDays) days"
                )
            }
            if let functioning = report.metrics.first(where: { $0.id == "functioning" }) {
                LabeledContent("Average Functional Impact", value: metricText(functioning))
            }
        }
    }

    private var symptomSection: some View {
        Section {
            if report.symptoms.isEmpty {
                Text("No symptoms were recorded in this period.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.symptoms.prefix(8)) { symptom in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(symptom.name)
                            Spacer()
                            Text(dayText(symptom.daysReported))
                                .foregroundStyle(.secondary)
                        }
                        Text("\(symptom.category) · average severity \(averageText(symptom.severity))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Most Frequent Symptoms")
        } footer: {
            Text("Symptoms are ranked by distinct days reported; repeated entries on one day count as one day.")
        }
    }

    private var functioningSection: some View {
        Section("Functioning") {
            if let functioning = report.metrics.first(where: { $0.id == "functioning" }) {
                LabeledContent("Functional Impact", value: metricText(functioning))
            }
        }
    }

    private var healthSection: some View {
        Section {
            if isLoadingHealth {
                ProgressView("Loading authorized Apple Health summaries…")
            } else if report.healthKitSummaries.isEmpty {
                Text("No authorized Apple Health summary is available for this period.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.healthKitSummaries.filter { $0.section != "Mental Health" }) { summary in
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(summary.label, value: summary.value)
                        Text(summary.section)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Sleep, Activity, Heart, and Weight")
        } footer: {
            Text("Only summary values are shown. Individual Apple Health measurements are not included.")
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
                    VStack(alignment: .leading, spacing: 3) {
                        Text(event.title)
                        Text(event.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let detail = event.detail { Text(detail).font(.subheadline) }
                    }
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
            ).addingLabs(labs.results(in: dateRange)))
        } footer: {
            Text("The PDF is generated locally, then opened in Apple's Share Sheet.")
        }
    }

    private var report: ReportData {
        ReportDataEngine.generate(
            type: .primaryCare,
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
}
