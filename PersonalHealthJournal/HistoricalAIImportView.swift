import SwiftData
import SwiftUI

struct HistoricalAIImportView: View {
    private enum Step { case entry, requestPreview, review }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SymptomDefinition.sortOrder) private var symptoms: [SymptomDefinition]

    let initialDate: Date

    @State private var selectedDate: Date
    @State private var originalNote = ""
    @State private var step: Step = .entry
    @State private var proposals: [HistoricalAIProposal] = []
    @State private var requestDraft: AIRequestDraft?
    @State private var isGenerating = false
    @State private var errorMessage: String?
    @State private var saved = false
    @FocusState private var noteIsFocused: Bool

    init(initialDate: Date) {
        self.initialDate = initialDate
        _selectedDate = State(initialValue: initialDate)
    }

    var body: some View {
        Form {
            switch step {
            case .entry: entrySections
            case .requestPreview: requestPreviewSections
            case .review: reviewSections
            }
        }
        .navigationTitle("Import Historical Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(step == .entry ? "Cancel" : "Back") {
                    if step == .entry { dismiss() } else { step = step == .review ? .requestPreview : .entry }
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { noteIsFocused = false }
            }
        }
        .alert("Unable to Save", isPresented: showingError) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The historical log could not be saved.")
        }
        .alert("Historical Log Saved", isPresented: $saved) {
            Button("Done") { dismiss() }
        } message: {
            Text("The original note and your approved observations were saved.")
        }
    }

    @ViewBuilder private var entrySections: some View {
        Section("Original Date") {
            DatePicker("Date", selection: $selectedDate, in: ...Date.now, displayedComponents: .date)
        }
        Section {
            TextEditor(text: $originalNote)
                .frame(minHeight: 180)
                .focused($noteIsFocused)
        } header: {
            Text("Original Note")
        } footer: {
            Text("Your text is kept exactly as pasted, including spacing and line breaks.")
        }
        Section {
            Button("Preview AI Request") {
                noteIsFocused = false
                requestDraft = AIRequestBuilder.historicalNoteImport(
                    date: selectedDate,
                    originalNote: originalNote,
                    allowedSymptomNames: activeSymptoms.map(\.name)
                )
                step = .requestPreview
            }
            .disabled(originalNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } footer: {
            Text("Nothing has been saved. This Phase 34 prototype creates suggestions locally; it does not transmit the note.")
        }
    }

    @ViewBuilder private var requestPreviewSections: some View {
        if let requestDraft {
            AIPrivacyPreviewView(
                request: requestDraft,
                isContinuing: isGenerating,
                onContinue: generateSuggestions
            )
        } else {
            Section {
                Text("Return and prepare the request again.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var reviewSections: some View {
        Section {
            if proposals.isEmpty {
                ContentUnavailableView(
                    "No Explicit Symptoms Found",
                    systemImage: "text.magnifyingglass",
                    description: Text("The original note can still be saved. No structured observations will be added.")
                )
            } else {
                ForEach($proposals) { $proposal in
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(proposal.symptomName, isOn: $proposal.isIncluded)
                        if proposal.isUncertain {
                            Label("Uncertain — review severity", systemImage: "questionmark.diamond.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Label("Explicitly stated", systemImage: "checkmark.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Picker("Severity", selection: $proposal.severity) {
                            Text("Mild").tag(1)
                            Text("Moderate").tag(2)
                            Text("Severe").tag(3)
                        }
                        .pickerStyle(.segmented)
                        .disabled(!proposal.isIncluded)
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            Text("Proposed Symptom Observations")
        } footer: {
            Text("Only checked observations will be saved. Suggestions are separate from the original note.")
        }
        Section("Original Note — Unchanged") {
            Text(originalNote).textSelection(.enabled)
        }
        Section {
            Button("Save Original and Approved Observations") { save() }
                .frame(maxWidth: .infinity)
        } footer: {
            Text("Nothing is written to the journal until you tap Save.")
        }
    }

    private var activeSymptoms: [SymptomDefinition] { symptoms.filter(\.isActive) }
    private var showingError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func save() {
        let timestamp = Calendar.autoupdatingCurrent.date(bySettingHour: 12, minute: 0, second: 0, of: selectedDate) ?? selectedDate
        modelContext.insert(JournalEvent(timestamp: timestamp, category: "Historical Note (Original)", notes: originalNote))

        for proposal in proposals where proposal.isIncluded {
            guard let symptom = activeSymptoms.first(where: { $0.name == proposal.symptomName }) else { continue }
            let episode = SymptomEpisode(
                symptomDefinitionID: symptom.id,
                startDate: timestamp,
                endDate: timestamp,
                notes: "Reviewed structured observation from historical note"
            )
            modelContext.insert(episode)
            modelContext.insert(SymptomChange(episodeID: episode.id, timestamp: timestamp, severity: proposal.severity))
        }

        do {
            try modelContext.save()
            saved = true
        } catch {
            modelContext.rollback()
            errorMessage = "Nothing was saved. Please try again."
        }
    }

    private func generateSuggestions(reviewedRoute: AIRoutingDecision) {
        guard let requestDraft else { return }
        let approvedRequest = AIRequestApproval.approve(requestDraft, for: reviewedRoute)
        isGenerating = true
        Task {
            do {
                let response = try await LocalHistoricalImportAIService().respond(to: approvedRequest)
                proposals = response.historicalProposals
                step = .review
            } catch {
                errorMessage = error.localizedDescription
            }
            isGenerating = false
        }
    }
}
