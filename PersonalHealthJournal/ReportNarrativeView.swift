import SwiftUI

enum ReportNarrativeBuilder {
    static func request(report: ReportData, dateRange: String) -> AIRequestDraft {
        let payload = AIAnalysisSummaryBuilder.payload(
            report: report,
            focus: .overall,
            periodLabel: dateRange
        )
        return AIRequestBuilder.reportNarrative(payload: AIAnalysisPayload(
            period: payload.period,
            focus: "\(report.type.title) narrative",
            aggregates: payload.aggregates
        ))
    }
}

struct LocalReportNarrativeAIService: AIService {
    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
        guard request.draft.purpose == .reportNarrative,
              let payload = request.draft.analysis else {
            throw AIServiceError.unsupportedPurpose
        }

        let recorded = payload.aggregates.filter {
            $0.section != "Data coverage" && !$0.value.hasPrefix("No recorded")
        }
        let narrative: String
        if recorded.isEmpty {
            narrative = "The selected period contains too little recorded data to create a meaningful narrative. Missing entries remain unknown."
        } else {
            let observations = recorded.prefix(5).map {
                let sample = $0.sampleSize.map { " (n=\($0))" } ?? ""
                return "\($0.label): \($0.value)\(sample)"
            }
            narrative = "During \(payload.period), the recorded summaries included \(observations.joined(separator: "; ")). These are descriptive summaries only; they do not establish a diagnosis, cause, or medication recommendation."
        }

        return AIServiceResponse(
            requestID: request.draft.id,
            historicalProposals: [],
            analysisText: narrative
        )
    }
}

struct ReportNarrativeSection: View {
    let report: ReportData
    let dateRange: String
    @Binding var narrative: String?

    @State private var requestDraft: AIRequestDraft?
    @State private var isPresentingPreview = false
    @State private var isGenerating = false
    @State private var errorMessage: String?
    @FocusState private var narrativeIsFocused: Bool

    var body: some View {
        Section {
            if narrative != nil {
                Text("AI-generated summary of recorded data")
                    .font(.headline)
                TextEditor(text: narrativeBinding)
                    .frame(minHeight: 130)
                    .accessibilityLabel("Editable AI-generated report summary")
                    .focused($narrativeIsFocused)

                HStack {
                    Button("Regenerate") { preparePreview() }
                    Spacer()
                    Button("Remove", role: .destructive) { narrative = nil }
                }
            } else {
                Button("Generate Optional AI Narrative") { preparePreview() }
            }
        } header: {
            Text("Optional Narrative")
        } footer: {
            Text("The report works without this narrative. Generated text is editable and included in the PDF only while it is present here.")
        }
        .sheet(isPresented: $isPresentingPreview) {
            NavigationStack {
                List {
                    if let requestDraft {
                        AIPrivacyPreviewView(
                            request: requestDraft,
                            isContinuing: isGenerating,
                            onContinue: generate
                        )
                    }
                }
                .navigationTitle("Narrative Privacy Preview")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { isPresentingPreview = false }
                    }
                }
            }
        }
        .alert("Narrative Unavailable", isPresented: showingError) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The optional narrative could not be generated.")
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { narrativeIsFocused = false }
            }
        }
    }

    private var narrativeBinding: Binding<String> {
        Binding(get: { narrative ?? "" }, set: { narrative = $0 })
    }
    private var showingError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func preparePreview() {
        requestDraft = ReportNarrativeBuilder.request(report: report, dateRange: dateRange)
        isPresentingPreview = true
    }

    private func generate(reviewedRoute: AIRoutingDecision) {
        guard let requestDraft else { return }
        isGenerating = true
        let approved = AIRequestApproval.approve(requestDraft, for: reviewedRoute)
        Task {
            do {
                let response = try await RoutedAIService().respond(to: approved)
                narrative = response.analysisText
                isPresentingPreview = false
            } catch {
                errorMessage = error.localizedDescription
            }
            isGenerating = false
        }
    }
}
