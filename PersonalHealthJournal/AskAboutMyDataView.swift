import SwiftData
import SwiftUI

enum AIQuestionDataset: String, CaseIterable, Hashable, Identifiable {
    case mood
    case physicalSymptoms
    case cognitiveSymptoms
    case sleep
    case medicationChanges

    var id: Self { self }

    var label: String {
        switch self {
        case .mood: "Mood and Daily Check-Ins"
        case .physicalSymptoms: "Physical Symptoms"
        case .cognitiveSymptoms: "Cognitive Symptoms"
        case .sleep: "Sleep"
        case .medicationChanges: "Medication Changes"
        }
    }

    var focus: AIAnalysisFocus {
        switch self {
        case .mood: .mood
        case .physicalSymptoms: .physicalSymptoms
        case .cognitiveSymptoms: .cognitiveSymptoms
        case .sleep: .sleep
        case .medicationChanges: .medicationChanges
        }
    }
}

enum AIQuestionRouter {
    static func datasets(for question: String) -> Set<AIQuestionDataset> {
        let words = question.lowercased()
        var result = Set<AIQuestionDataset>()

        if containsAny(words, ["sleep", "slept", "rest", "bedtime", "insomnia"]) {
            result.insert(.sleep)
        }
        if containsAny(words, ["mood", "anxiety", "energy", "irritab", "motivation", "depress"]) {
            result.insert(.mood)
        }
        if containsAny(words, ["headache", "nausea", "dizz", "fatigue", "pain", "physical symptom"]) {
            result.insert(.physicalSymptoms)
        }
        if containsAny(words, ["cognit", "memory", "concentrat", "mental effort", "brain fog"]) {
            result.insert(.cognitiveSymptoms)
        }
        if containsAny(words, ["medication", "medicine", "dose", "dosage", "prescription", "pill"]) {
            result.formUnion([.medicationChanges, .mood, .physicalSymptoms, .cognitiveSymptoms])
        }
        if containsAny(words, ["symptom"]) {
            result.formUnion([.physicalSymptoms, .cognitiveSymptoms])
        }
        if containsAny(words, ["pcp", "primary care", "doctor", "appointment", "mention"]) {
            result.formUnion([.physicalSymptoms, .cognitiveSymptoms, .sleep, .medicationChanges])
        }

        return result.isEmpty ? Set(AIQuestionDataset.allCases) : result
    }

    private static func containsAny(_ text: String, _ terms: [String]) -> Bool {
        terms.contains { text.contains($0) }
    }
}

enum AIQuestionSummaryBuilder {
    static func payload(
        question: String,
        current: ReportData,
        previous: ReportData,
        datasets: Set<AIQuestionDataset>,
        periodLabel: String
    ) -> AIAnalysisPayload {
        let ordered = AIQuestionDataset.allCases.filter(datasets.contains)
        let currentValues = selectedValues(from: current, datasets: ordered)
        let previousValues = selectedValues(from: previous, datasets: ordered)

        let aggregates = currentValues.map {
            AIAggregateValue(
                section: "Current period — \($0.section)", label: $0.label,
                value: $0.value, sampleSize: $0.sampleSize, source: $0.source
            )
        } + previousValues.map {
            AIAggregateValue(
                section: "Previous comparison period — \($0.section)", label: $0.label,
                value: $0.value, sampleSize: $0.sampleSize, source: $0.source
            )
        }

        return AIAnalysisPayload(
            period: periodLabel,
            focus: ordered.map(\.label).joined(separator: ", "),
            question: question,
            aggregates: aggregates
        )
    }

    private static func selectedValues(
        from report: ReportData,
        datasets: [AIQuestionDataset]
    ) -> [AIAggregateValue] {
        var result: [AIAggregateValue] = []
        var seen = Set<String>()

        for dataset in datasets {
            let unfilteredValues = AIAnalysisSummaryBuilder.payload(
                report: report, focus: dataset.focus, periodLabel: ""
            ).aggregates
            let allowedCoverage: Set<String> = switch dataset {
            case .mood: ["Daily Check-Ins", "Overall Mood"]
            case .physicalSymptoms, .cognitiveSymptoms: ["Symptoms"]
            case .sleep, .medicationChanges: []
            }
            let values = unfilteredValues.filter {
                $0.section != "Data coverage" || allowedCoverage.contains($0.label)
            }
            for value in values where seen.insert(value.id).inserted {
                // Keep question payloads concise when many symptoms exist.
                let countInSection = result.filter { $0.section == value.section }.count
                if value.section.contains("symptom") || value.section.contains("Symptom") {
                    guard countInSection < 6 else { continue }
                }
                result.append(value)
            }
        }
        return result
    }
}

struct AskAboutMyDataView: View {
    private enum Step { case question, privacyPreview, result }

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
    @State private var question = ""
    @State private var selectedDatasets = Set<AIQuestionDataset>()
    @State private var healthSnapshot: HealthKitSnapshot?
    @State private var requestDraft: AIRequestDraft?
    @State private var resultText = ""
    @State private var resultTier = AITier.journalOnly
    @State private var resultPresentation: AIAnalysisPresentation?
    @State private var step = Step.question
    @State private var isContinuing = false
    @State private var errorMessage: String?
    @FocusState private var questionIsFocused: Bool

    var body: some View {
        List {
            switch step {
            case .question: questionSections
            case .privacyPreview:
                if let requestDraft {
                    AIPrivacyPreviewView(request: requestDraft, isContinuing: isContinuing, onContinue: answer)
                }
            case .result: resultSections
            }
        }
        .navigationTitle("Ask About My Data")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if step != .question {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { step = step == .result ? .privacyPreview : .question }
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { questionIsFocused = false }
            }
        }
        .task {
            healthSnapshot = await healthKit.reportSnapshot(in: combinedRange)
        }
        .alert("Answer Unavailable", isPresented: showingError) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The answer could not be generated.")
        }
    }

    @ViewBuilder private var questionSections: some View {
        Section("Question") {
            TextField("What would you like to know?", text: $question, axis: .vertical)
                .lineLimit(3...6)
                .focused($questionIsFocused)
        }
        Section("Examples") {
            ForEach([
                "Has my sleep improved?",
                "Are headaches more common after poor sleep?",
                "Which symptoms are improving?",
                "What changed after a dose change?",
                "What should I mention at my PCP appointment?"
            ], id: \.self) { example in
                Button(example) { question = example }
                    .foregroundStyle(.primary)
            }
        }
        Section {
            Button("Determine Relevant Data") { preparePreview() }
                .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .frame(maxWidth: .infinity)
        } footer: {
            Text("The app selects and summarizes relevant local data for the last 30 days and the preceding 30 days. It does not send your entire database.")
        }
    }

    @ViewBuilder private var resultSections: some View {
        Section("Question") { Text(question) }
        Section("Datasets Used") {
            ForEach(AIQuestionDataset.allCases.filter(selectedDatasets.contains)) {
                Label($0.label, systemImage: "checkmark.circle.fill")
            }
        }
        if let resultPresentation {
            AIAnalysisPresentationSections(presentation: resultPresentation)
        } else {
            Section("Answer from Recorded Summaries") {
                Text(resultText)
                    .lineSpacing(4)
            }
        }
        Section {
            Label(resultTier.label, systemImage: resultTier == .onDeviceApple ? "apple.intelligence" : "iphone")
                .foregroundStyle(.secondary)
        } footer: {
            Text("This answer is based only on the reviewed aggregates and remains subject to the medical guardrails.")
        }
    }

    private var currentRange: StatisticsDateRange {
        StatisticsDateRange.thirtyDays(endingOn: .now)
    }
    private var previousRange: StatisticsDateRange { currentRange.previousPeriod }
    private var combinedRange: StatisticsDateRange {
        StatisticsDateRange(start: previousRange.start, end: currentRange.end)
    }
    private var periodLabel: String {
        "Last 30 days compared with the preceding 30 days"
    }
    private var source: ReportSourceData {
        ReportSourceData(
            checkIns: checkIns, symptomDefinitions: symptomDefinitions, dailySymptoms: dailySymptoms,
            symptomEpisodes: symptomEpisodes, symptomChanges: symptomChanges, medications: medications,
            medicationEvents: medicationEvents, journalEvents: journalEvents, reportMarkers: reportMarkers
        )
    }
    private var currentReport: ReportData {
        ReportDataEngine.generate(type: .complete, dateRange: currentRange, source: source, authorizedHealthKitSnapshot: healthSnapshot)
    }
    private var previousReport: ReportData {
        ReportDataEngine.generate(type: .complete, dateRange: previousRange, source: source, authorizedHealthKitSnapshot: healthSnapshot)
    }
    private var showingError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func preparePreview() {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedDatasets = AIQuestionRouter.datasets(for: trimmed)
        let payload = AIQuestionSummaryBuilder.payload(
            question: trimmed, current: currentReport, previous: previousReport,
            datasets: selectedDatasets, periodLabel: periodLabel
        )
        requestDraft = AIRequestBuilder.askAboutData(payload: payload)
        step = .privacyPreview
    }

    private func answer() {
        guard let requestDraft else { return }
        isContinuing = true
        let approved = AIRequestApproval.approve(requestDraft)
        Task {
            do {
                let response = try await RoutedAIService().respond(to: approved)
                resultText = response.analysisText ?? "No answer was returned."
                resultTier = response.tier
                resultPresentation = response.presentation
                step = .result
            } catch {
                errorMessage = error.localizedDescription
            }
            isContinuing = false
        }
    }
}
