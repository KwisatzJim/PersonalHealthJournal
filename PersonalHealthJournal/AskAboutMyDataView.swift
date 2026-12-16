import NaturalLanguage
import SwiftData
import SwiftUI

struct SemanticJournalRecord: Equatable {
    let id: UUID
    let date: Date
    let category: String
    let text: String
}

enum LocalSemanticJournalRetriever {
    typealias Distance = (_ question: String, _ recordText: String) -> Double?

    static func retrieve(
        question: String,
        records: [SemanticJournalRecord],
        limit: Int = 6,
        maximumDistance: Double = 0.75,
        distance: Distance? = nil
    ) -> [AIJournalExcerpt] {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty, limit > 0 else { return [] }

        let calculateDistance = distance ?? appleSentenceDistance
        return records.compactMap { record -> (SemanticJournalRecord, Double)? in
            let trimmedText = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedText.isEmpty,
                  isEligible(recordText: trimmedText, for: trimmedQuestion) else { return nil }
            let lexicalScore = lexicalDistance(between: trimmedQuestion, and: trimmedText)
            // Use the stronger of semantic similarity and meaningful word overlap.
            // A valid embedding score must not suppress an obvious phrase match.
            let score = record.category == "Word-Finding Difficulty"
                && isWordFindingQuestion(trimmedQuestion)
                ? 0
                : min(calculateDistance(trimmedQuestion, trimmedText) ?? 2, lexicalScore)
            guard score <= maximumDistance else { return nil }
            return (record, score)
        }
        .sorted {
            if $0.1 == $1.1 { return $0.0.date > $1.0.date }
            return $0.1 < $1.1
        }
        .prefix(limit)
        .map {
            AIJournalExcerpt(id: $0.0.id, date: $0.0.date, category: $0.0.category, text: $0.0.text)
        }
    }

    private static func appleSentenceDistance(_ question: String, _ text: String) -> Double? {
        guard let embedding = NLEmbedding.sentenceEmbedding(for: .english) else { return nil }
        return embedding.distance(between: question, and: text)
    }

    private static func lexicalDistance(between question: String, and text: String) -> Double {
        let ignored = Set(["about", "after", "again", "days", "did", "have", "when", "where", "which", "with", "from", "that", "this", "what", "were"])
        let questionWords = Set(words(in: question)).subtracting(ignored)
        let textWords = Set(words(in: text)).subtracting(ignored)
        guard !questionWords.isEmpty else { return 2 }
        let overlap = questionWords.intersection(textWords).count
        return overlap == 0 ? 2 : 1 - (Double(overlap) / Double(questionWords.count))
    }

    private static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func isEligible(recordText: String, for question: String) -> Bool {
        guard isWordFindingQuestion(question) else { return true }
        let text = recordText.lowercased()
        let mentionsWords = text.contains("word") || text.contains("name")
        let mentionsDifficulty = ["difficult", "trouble", "couldn't", "could not", "unable", "struggl", "finding", "thinking", "recall"]
            .contains { text.contains($0) }
        return mentionsWords && mentionsDifficulty
    }

    static func isWordFindingQuestion(_ question: String) -> Bool {
        let text = question.lowercased()
        return (text.contains("word") || text.contains("name"))
            && (text.contains("remember") || text.contains("recall") || text.contains("find") || text.contains("think"))
    }

    static func matchingSymptomNames(question: String, symptomNames: [String]) -> [String] {
        let questionWords = words(in: question)
        return symptomNames.filter { name in
            words(in: name).contains { symptomWord in
                questionWords.contains { wordsReferToSameTerm($0, symptomWord) }
            }
        }
    }

    static func recordsSupportingNamedSymptoms(
        question: String,
        symptomNames: [String],
        records: [SemanticJournalRecord]
    ) -> [SemanticJournalRecord] {
        guard AIModelRouter.isExactDateQuestion(question) else { return records }
        let matchingNames = matchingSymptomNames(question: question, symptomNames: symptomNames)
        guard !matchingNames.isEmpty else { return records }
        let evidenceWords = matchingNames.flatMap(words)

        return records.filter { record in
            let recordWords = words(in: record.text)
            return recordWords.indices.contains { index in
                guard evidenceWords.contains(where: { wordsReferToSameTerm(recordWords[index], $0) }) else {
                    return false
                }
                let precedingWords = recordWords[max(0, index - 2)..<index]
                return !precedingWords.contains(where: { ["no", "not", "without", "denies", "denied"].contains($0) })
            }
        }
    }

    private static func wordsReferToSameTerm(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard lhs.count >= 4, rhs.count >= 4 else { return false }
        return lhs.prefix(4) == rhs.prefix(4)
    }
}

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

/// Reports accept only an exact date match. Publish both periods together so
/// a refresh cannot pair a new current period with a stale previous period.
struct QuestionSleepHistory {
    let current: HealthKitSnapshot?
    let previous: HealthKitSnapshot?

    @MainActor
    static func load(
        current range: StatisticsDateRange,
        read: (StatisticsDateRange) async -> HealthKitSnapshot?
    ) async -> Self {
        let current = await read(range)
        let previous = await read(range.previousPeriod)
        return Self(current: current, previous: previous)
    }
}

enum AIQuestionSummaryBuilder {
    static func payload(
        question: String,
        current: ReportData,
        previous: ReportData,
        datasets: Set<AIQuestionDataset>,
        periodLabel: String,
        relevantJournalExcerpts: [AIJournalExcerpt] = []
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
            aggregates: aggregates,
            relevantJournalExcerpts: relevantJournalExcerpts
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
    @AppStorage("aiProcessingPreference") private var processingPreferenceRaw = AIProcessingPreference.automatic.rawValue
    @State private var question = ""
    @State private var today = Date.now
    @State private var selectedDatasets = Set<AIQuestionDataset>()
    @State private var isPreparing = false
    @State private var requestDraft: AIRequestDraft?
    @State private var resultText = ""
    @State private var resultTier = AITier.journalOnly
    @State private var resultPresentation: AIAnalysisPresentation?
    @State private var resultProviderNote: String?
    @State private var step = Step.question
    @State private var isContinuing = false
    @State private var errorMessage: String?
    @FocusState private var questionIsFocused: Bool

    var body: some View {
        List {
            switch step {
            case .question: questionSections.disabled(isPreparing)
            case .privacyPreview:
                if let requestDraft {
                    AIPrivacyPreviewView(
                        request: requestDraft,
                        isContinuing: isContinuing,
                        analysisLevel: processingPreference.analysisLevel,
                        onContinue: answer
                    )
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
                        .disabled(isContinuing)
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { questionIsFocused = false }
            }
        }
        .onAppear { today = .now }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .task(id: isPreparing) {
            guard isPreparing else { return }
            await preparePreview()
            isPreparing = false
        }
        .alert("Answer Unavailable", isPresented: showingError) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The answer could not be generated.")
        }
    }

    @ViewBuilder private var questionSections: some View {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan = trimmed.isEmpty ? nil : JournalQuestionParser.parse(trimmed, definitions: symptomDefinitions, today: today)
        Section("Question") {
            TextField("What would you like to know?", text: $question, axis: .vertical)
                .lineLimit(3...6)
                .focused($questionIsFocused)
            if let plan {
                NavigationLink {
                    JournalAnswerView(question: trimmed, plan: plan)
                } label: {
                    Label(plan.intent == .medicationChange ? "Choose a medication change" : "Answer from my journal",
                          systemImage: "iphone")
                        .foregroundStyle(.tint)
                }
            }
        }
        if let plan {
            Section {
                Text(planExplanation(plan)).font(.subheadline).foregroundStyle(.secondary)
            } header: {
                Text("Calculated on this iPhone")
            } footer: {
                Text("Uses recorded ratings and dates without an AI request. It does not search the text of notes.")
            }
        }

        if plan == nil {
            analysisControls
        }
        Section("Examples") {
            ForEach([
                "When did I first log dizziness?",
                "Which days did I log brain fog in the last two weeks?",
                "How have my headaches changed over the past three months?",
                "Which symptoms did I record most frequently last month?",
                "What changed after a dose change?",
                "Has my sleep improved?",
                "Which symptoms are improving?",
                "Are headaches more common after poor sleep?",
                "What should I mention at my PCP appointment?"
            ], id: \.self) { example in
                Button(example) {
                    questionIsFocused = false
                    question = example
                }
                .foregroundStyle(.primary)
            }
        }
        if plan != nil {
            Section {
                DisclosureGroup("Other analysis options") {
                    analysisOptions
                }
            } footer: {
                Text("The separate analysis uses 30-day summaries and relevant excerpts. Review the request before continuing.")
            }
        }
    }

    private func planExplanation(_ plan: JournalQuestionPlan) -> String {
        if plan.intent == .medicationChange {
            return "Select a logged start, stop or dose change to compare up to 30 complete days on each side."
        }
        let period = plan.range?.reportDatesText ?? "All recorded dates"
        if plan.intent == .measureChange(.sleep) {
            return period + " · Uses available Apple Health sleep readings and the preceding period."
        }
        let symptom = symptomDefinitions.first { $0.id == plan.symptomID }?.name
        return [symptom, period].compactMap { $0 }.joined(separator: " · ")
    }

    private var analysisControls: some View {
        Section {
            analysisOptions
        } header: {
            Text("Review for analysis")
        } footer: {
            Text("For other questions, review the selected summaries and excerpts before continuing. Summaries cover the last 30 days and the preceding 30 days. Relevant excerpts can come from older records.")
        }
    }

    @ViewBuilder private var analysisOptions: some View {
        Picker("Processing", selection: $processingPreferenceRaw) {
            ForEach(AIProcessingPreference.allCases) { preference in
                Text(preference.label).tag(preference.rawValue)
            }
        }
        Text(processingPreference == .localOnly
             ? "Local Only uses the journal without Apple Intelligence or a cloud service."
             : "Automatic chooses the most private available option that fits the request and never silently uses ChatGPT.")
            .font(.footnote).foregroundStyle(.secondary)
        Button(isPreparing ? "Preparing preview…" : "Determine Relevant Data") { isPreparing = true }
            .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var resultSections: some View {
        Section("Question") { Text(question) }
        Section("Datasets Used") {
            ForEach(AIQuestionDataset.allCases.filter(selectedDatasets.contains)) {
                Label($0.label, systemImage: "checkmark.circle.fill")
            }
        }
        if let excerpts = requestDraft?.analysis?.relevantJournalExcerpts, !excerpts.isEmpty {
            Section {
                NavigationLink("Review supporting excerpts (\(excerpts.count))") {
                    List(excerpts) { excerpt in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(excerpt.category).font(.headline)
                            Text(excerpt.date.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
                            Text(excerpt.text)
                        }
                    }
                    .navigationTitle("Reviewed excerpts")
                }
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
            if let providerNote = resultProviderNote {
                Text(providerNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("This answer is based only on the reviewed aggregates and remains subject to the medical guardrails.")
        }
    }

    private var currentRange: StatisticsDateRange {
        StatisticsDateRange.thirtyDays(endingOn: .now)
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
    private var showingError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private var processingPreference: AIProcessingPreference {
        AIProcessingPreference(rawValue: processingPreferenceRaw) ?? .automatic
    }

    private func preparePreview() async {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedDatasets = AIQuestionRouter.datasets(for: trimmed)
        let range = currentRange
        var sleepHistory: QuestionSleepHistory?
        if selectedDatasets.contains(.sleep) {
            sleepHistory = await QuestionSleepHistory.load(current: range) { period in
                await healthKit.sleepSnapshot(in: period)
            }
        }
        guard !Task.isCancelled else { return }
        let currentReport = ReportDataEngine.generate(
            type: .complete, dateRange: range, source: source,
            authorizedHealthKitSnapshot: sleepHistory?.current
        )
        let previousReport = ReportDataEngine.generate(
            type: .complete, dateRange: range.previousPeriod, source: source,
            authorizedHealthKitSnapshot: sleepHistory?.previous
        )
        let symptomNames = symptomDefinitions.map(\.name)
        let journalRecords = LocalSemanticJournalRetriever.recordsSupportingNamedSymptoms(
            question: trimmed,
            symptomNames: symptomNames,
            records: semanticJournalRecords
        )
        let relevantJournalExcerpts = LocalSemanticJournalRetriever.retrieve(
            question: trimmed,
            records: journalRecords + symptomDateRecords(for: trimmed)
        )
        let payload = AIQuestionSummaryBuilder.payload(
            question: trimmed, current: currentReport, previous: previousReport,
            datasets: selectedDatasets, periodLabel: periodLabel,
            relevantJournalExcerpts: relevantJournalExcerpts
        )
        requestDraft = AIRequestBuilder.askAboutData(payload: payload)
        step = .privacyPreview
    }

    private var semanticJournalRecords: [SemanticJournalRecord] {
        let checkInRecords = checkIns.compactMap { checkIn -> SemanticJournalRecord? in
            guard let notes = checkIn.notes,
                  !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return SemanticJournalRecord(
                id: checkIn.id,
                date: checkIn.entryDate,
                category: "Daily Check-In",
                text: notes
            )
        }
        let eventRecords = journalEvents.compactMap { event -> SemanticJournalRecord? in
            guard !JournalEventCategory.isDedicatedRecord(event.category) else { return nil }
            guard let notes = event.notes,
                  !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return SemanticJournalRecord(
                id: event.id,
                date: event.timestamp,
                category: JournalEventCategory.label(for: event.category),
                text: notes
            )
        }
        return checkInRecords + eventRecords
    }

    private func symptomDateRecords(for question: String) -> [SemanticJournalRecord] {
        let matchingNames = Set(LocalSemanticJournalRetriever.matchingSymptomNames(
            question: question,
            symptomNames: symptomDefinitions.map(\.name)
        ))
        let matchingDefinitions = symptomDefinitions.filter { matchingNames.contains($0.name) }
        let matchingIDs = Set(matchingDefinitions.map(\.id))
        let namesByID = Dictionary(uniqueKeysWithValues: matchingDefinitions.map { ($0.id, $0.name) })
        guard !matchingIDs.isEmpty else { return [] }

        let checkInsByID = Dictionary(uniqueKeysWithValues: checkIns.map { ($0.id, $0) })
        let dailyRecords = dailySymptoms.compactMap { observation -> SemanticJournalRecord? in
            guard observation.severity > 0,
                  matchingIDs.contains(observation.symptomDefinitionID),
                  let symptomName = namesByID[observation.symptomDefinitionID],
                  let checkIn = checkInsByID[observation.checkInID] else { return nil }
            return SemanticJournalRecord(
                id: observation.id,
                date: checkIn.entryDate,
                category: symptomName,
                text: "\(symptomName) was recorded with severity \(observation.severity)."
            )
        }
        let episodeRecords = symptomEpisodes.compactMap { episode -> SemanticJournalRecord? in
            guard matchingIDs.contains(episode.symptomDefinitionID),
                  let symptomName = namesByID[episode.symptomDefinitionID] else { return nil }
            return SemanticJournalRecord(
                id: episode.id,
                date: episode.startDate,
                category: symptomName,
                text: "\(symptomName) was recorded."
            )
        }
        return dailyRecords + episodeRecords
    }

    private func answer(reviewedRoute: AIRoutingDecision) {
        guard let requestDraft else { return }
        isContinuing = true
        let approved = AIRequestApproval.approve(requestDraft, for: reviewedRoute)
        Task {
            do {
                let response = try await RoutedAIService(
                    analysisLevel: processingPreference.analysisLevel
                ).respond(to: approved)
                resultText = response.analysisText ?? "No answer was returned."
                resultTier = response.tier
                resultPresentation = response.presentation
                resultProviderNote = response.providerNote
                step = .result
            } catch {
                errorMessage = error.localizedDescription
            }
            isContinuing = false
        }
    }
}
