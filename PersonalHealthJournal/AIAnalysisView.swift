import SwiftData
import SwiftUI

enum AIAnalysisPeriod: String, CaseIterable, Identifiable {
    case last7Days
    case last30Days
    case sinceLastAppointment
    case custom

    var id: Self { self }
    var label: String {
        switch self {
        case .last7Days: "Last 7 Days"
        case .last30Days: "Last 30 Days"
        case .sinceLastAppointment: "Since Last Appointment"
        case .custom: "Custom Period"
        }
    }
}

enum AIAnalysisFocus: String, CaseIterable, Identifiable {
    case overall
    case mood
    case physicalSymptoms
    case cognitiveSymptoms
    case sleep
    case medicationChanges

    var id: Self { self }
    var label: String {
        switch self {
        case .overall: "Overall"
        case .mood: "Mood"
        case .physicalSymptoms: "Physical Symptoms"
        case .cognitiveSymptoms: "Cognitive Symptoms"
        case .sleep: "Sleep"
        case .medicationChanges: "Medication Changes"
        }
    }
}

enum AIAnalysisSummaryBuilder {
    static func payload(
        report: ReportData,
        focus: AIAnalysisFocus,
        periodLabel: String
    ) -> AIAnalysisPayload {
        var values = report.coverage.map {
            AIAggregateValue(
                section: "Data coverage",
                label: $0.label,
                value: "\($0.recordedDays) of \($0.expectedDays) days",
                sampleSize: $0.recordedDays,
                source: "User-entered aggregate"
            )
        }

        if focus == .overall || focus == .mood {
            let metricIDs = Set(["mood", "anxiety", "energy", "irritability", "motivation"])
            values += report.metrics.filter { metricIDs.contains($0.id) }.map {
                AIAggregateValue(
                    section: "Mood and mental state",
                    label: $0.label,
                    value: $0.summary.mean.map { $0.formatted(.number.precision(.fractionLength(1))) + " average" } ?? "No recorded values",
                    sampleSize: $0.summary.count,
                    source: "User-entered aggregate"
                )
            }
        }

        if focus == .overall || focus == .physicalSymptoms || focus == .cognitiveSymptoms {
            let selectedSymptoms = report.symptoms.filter {
                focus == .overall
                    || (focus == .cognitiveSymptoms && $0.category == "Cognitive")
                    || (focus == .physicalSymptoms && $0.category != "Cognitive")
            }
            values += selectedSymptoms.map {
                AIAggregateValue(
                    section: focus == .cognitiveSymptoms ? "Cognitive symptoms" : "Symptom statistics",
                    label: $0.name,
                    value: "\($0.daysReported) recorded days; average severity \($0.severity.mean?.formatted(.number.precision(.fractionLength(1))) ?? "unavailable")",
                    sampleSize: $0.severity.count,
                    source: "User-entered aggregate"
                )
            }
        }

        if focus == .overall || focus == .sleep {
            values += report.healthKitSummaries.filter { $0.section == "Sleep" }.map {
                AIAggregateValue(
                    section: "Sleep summaries",
                    label: $0.label,
                    value: $0.value,
                    sampleSize: nil,
                    source: "Apple Health aggregate"
                )
            }
        }

        if focus == .overall || focus == .medicationChanges {
            let medicationEvents = report.notableEvents.filter { $0.category == "Medication" }
            for (title, events) in Dictionary(grouping: medicationEvents, by: \.title).sorted(by: { $0.key < $1.key }) {
                values.append(AIAggregateValue(
                    section: "Medication events",
                    label: title,
                    value: "\(events.count) recorded event\(events.count == 1 ? "" : "s")",
                    sampleSize: events.count,
                    source: "User-entered aggregate"
                ))
            }
        }

        return AIAnalysisPayload(period: periodLabel, focus: focus.label, aggregates: values)
    }
}

struct LocalAggregateAnalysisAIService: AIService {
    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
        guard request.draft.purpose == .aggregateAnalysis || request.draft.purpose == .askAboutData,
              let payload = request.draft.analysis else {
            throw AIServiceError.unsupportedPurpose
        }

        let meaningful = payload.aggregates.filter { !$0.value.hasPrefix("No recorded") }
        let text: String
        if meaningful.filter({ $0.section != "Data coverage" }).isEmpty {
            text = "There is not enough recorded \(payload.focus.lowercased()) data in \(payload.period) to describe a pattern. The coverage figures above show what was available."
        } else {
            let details = meaningful.prefix(8).map {
                let sample = $0.sampleSize.map { " (n=\($0))" } ?? ""
                return "• [\($0.source)] \($0.label): \($0.value)\(sample)"
            }.joined(separator: "\n")
            let opening = payload.question.map { "For your question, “\($0)”, the selected local summaries show:" }
                ?? "For \(payload.period), the locally calculated \(payload.focus.lowercased()) summaries show:"
            text = "\(opening)\n\n\(details)\n\nThis limited interpretation does not establish a diagnosis or cause. Missing entries are unknown rather than normal findings. Medication decisions should be discussed with a clinician."
        }

        return AIServiceResponse(
            requestID: request.draft.id,
            historicalProposals: [],
            analysisText: text
        )
    }
}

struct AIAnalysisView: View {
    private enum Step { case configure, privacyPreview, result }

    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptomDefinitions: [SymptomDefinition]
    @Query private var dailySymptoms: [DailySymptomObservation]
    @Query private var symptomEpisodes: [SymptomEpisode]
    @Query private var symptomChanges: [SymptomChange]
    @Query private var medications: [Medication]
    @Query private var medicationEvents: [MedicationEvent]
    @Query private var journalEvents: [JournalEvent]
    @Query private var reportMarkers: [PatientReportMarker]

    @AppStorage("aiLastAppointment") private var lastAppointmentTime = 0.0
    @StateObject private var healthKit = HealthKitService()
    @State private var period = AIAnalysisPeriod.last30Days
    @State private var focus = AIAnalysisFocus.overall
    @State private var customStart = Calendar.autoupdatingCurrent.date(byAdding: .day, value: -29, to: .now)!
    @State private var customEnd = Date.now
    @State private var healthSnapshot: HealthKitSnapshot?
    @State private var requestDraft: AIRequestDraft?
    @State private var resultText = ""
    @State private var step = Step.configure
    @State private var isContinuing = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            switch step {
            case .configure: configurationSections
            case .privacyPreview:
                if let requestDraft {
                    AIPrivacyPreviewView(request: requestDraft, isContinuing: isContinuing, onContinue: analyze)
                }
            case .result: resultSections
            }
        }
        .navigationTitle("AI Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if step != .configure {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { step = step == .result ? .privacyPreview : .configure }
                }
            }
        }
        .task(id: dateRangeKey) {
            healthSnapshot = await healthKit.reportSnapshot(in: dateRange)
        }
        .alert("Analysis Unavailable", isPresented: showingError) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The analysis could not be generated.")
        }
    }

    @ViewBuilder private var configurationSections: some View {
        Section("Period") {
            Picker("Analysis Period", selection: $period) {
                ForEach(AIAnalysisPeriod.allCases) { Text($0.label).tag($0) }
            }
            if period == .sinceLastAppointment {
                DatePicker("Last Appointment", selection: lastAppointmentBinding, in: ...Date.now, displayedComponents: .date)
            } else if period == .custom {
                DatePicker("Start", selection: $customStart, in: ...customEnd, displayedComponents: .date)
                DatePicker("End", selection: $customEnd, in: customStart...Date.now, displayedComponents: .date)
            }
        }
        Section("Focus") {
            Picker("Focus", selection: $focus) {
                ForEach(AIAnalysisFocus.allCases) { Text($0.label).tag($0) }
            }
        }
        Section {
            Button("Review Information to Share") { preparePreview() }
                .frame(maxWidth: .infinity)
        } footer: {
            Text("Statistics are calculated locally first. Journal text, individual records, and raw Apple Health measurements are excluded.")
        }
    }

    @ViewBuilder private var resultSections: some View {
        Section("Analysis of Recorded Summaries") {
            Text(resultText)
        }
        Section {
            Label("Local prototype — no network AI provider is connected yet.", systemImage: "iphone")
                .foregroundStyle(.secondary)
        } footer: {
            Text("This output is an interpretation of recorded aggregates, not a diagnosis or a replacement for medical care.")
        }
    }

    private var source: ReportSourceData {
        ReportSourceData(
            checkIns: checkIns, symptomDefinitions: symptomDefinitions, dailySymptoms: dailySymptoms,
            symptomEpisodes: symptomEpisodes, symptomChanges: symptomChanges, medications: medications,
            medicationEvents: medicationEvents, journalEvents: journalEvents, reportMarkers: reportMarkers
        )
    }

    private var report: ReportData {
        ReportDataEngine.generate(type: .complete, dateRange: dateRange, source: source, authorizedHealthKitSnapshot: healthSnapshot)
    }

    private var dateRange: StatisticsDateRange {
        let calendar = Calendar.autoupdatingCurrent
        switch period {
        case .last7Days: return StatisticsDateRange.sevenDays(endingOn: Date.now)
        case .last30Days: return StatisticsDateRange.thirtyDays(endingOn: Date.now)
        case .sinceLastAppointment:
            return StatisticsDateRange(start: calendar.startOfDay(for: lastAppointmentDate), end: tomorrow)
        case .custom:
            return StatisticsDateRange(start: calendar.startOfDay(for: customStart), end: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: customEnd))!)
        }
    }

    private var tomorrow: Date {
        Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1, to: Calendar.autoupdatingCurrent.startOfDay(for: .now))!
    }
    private var lastAppointmentDate: Date {
        lastAppointmentTime == 0 ? Calendar.autoupdatingCurrent.date(byAdding: .day, value: -30, to: .now)! : Date(timeIntervalSince1970: lastAppointmentTime)
    }
    private var lastAppointmentBinding: Binding<Date> {
        Binding(get: { lastAppointmentDate }, set: { lastAppointmentTime = $0.timeIntervalSince1970 })
    }
    private var periodLabel: String {
        "\(dateRange.start.formatted(date: .abbreviated, time: .omitted)) – \(dateRange.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted))"
    }
    private var dateRangeKey: String { "\(dateRange.start.timeIntervalSince1970)-\(dateRange.end.timeIntervalSince1970)" }
    private var showingError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func preparePreview() {
        let payload = AIAnalysisSummaryBuilder.payload(report: report, focus: focus, periodLabel: periodLabel)
        requestDraft = AIRequestBuilder.aggregateAnalysis(payload: payload)
        step = .privacyPreview
    }

    private func analyze() {
        guard let requestDraft else { return }
        isContinuing = true
        let approved = AIRequestApproval.approve(requestDraft)
        Task {
            do {
                let response = try await LocalAggregateAnalysisAIService().respond(to: approved)
                resultText = response.analysisText ?? "No analysis was returned."
                step = .result
            } catch {
                errorMessage = error.localizedDescription
            }
            isContinuing = false
        }
    }
}
