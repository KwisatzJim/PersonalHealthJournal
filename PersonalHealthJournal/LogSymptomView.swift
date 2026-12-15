import SwiftData
import SwiftUI

struct LogSymptomView: View {
    @Query(sort: \SymptomDefinition.sortOrder) private var symptoms: [SymptomDefinition]
    @Query(sort: \SymptomEpisode.startDate, order: .reverse) private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @State private var searchText = ""

    var body: some View {
        List {
            if !favoriteSymptoms.isEmpty {
                Section("Frequent") {
                    ForEach(favoriteSymptoms) { symptom in
                        symptomLink(symptom)
                    }
                }
            }

            if !otherSymptoms.isEmpty {
                Section("Other") {
                    ForEach(otherSymptoms) { symptom in
                        symptomLink(symptom)
                    }
                }
            }

            if searchText.isEmpty && !episodes.isEmpty {
                Section("Saved Entries") {
                    ForEach(episodes) { episode in
                        NavigationLink {
                            SymptomEpisodeDetailView(
                                episode: episode,
                                symptomName: symptomName(for: episode)
                            )
                        } label: {
                            savedEpisodeRow(episode)
                        }
                    }
                }
            }
        }
        .navigationTitle("Log a Symptom")
        .searchable(text: $searchText, prompt: "Search symptoms")
        .overlay {
            if filteredSymptoms.isEmpty && !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if filteredSymptoms.isEmpty && episodes.isEmpty {
                ContentUnavailableView("No Symptoms to Log", systemImage: "waveform.path.ecg")
            }
        }
    }

    private var filteredSymptoms: [SymptomDefinition] {
        symptoms.filter {
            $0.isActive && (
                searchText.isEmpty ||
                $0.name.localizedCaseInsensitiveContains(searchText)
            )
        }
    }

    private var favoriteSymptoms: [SymptomDefinition] {
        filteredSymptoms.filter(\.isFavorite)
    }

    private var otherSymptoms: [SymptomDefinition] {
        filteredSymptoms.filter { !$0.isFavorite }
    }

    private func symptomLink(_ symptom: SymptomDefinition) -> some View {
        NavigationLink(symptom.name) {
            NewSymptomEpisodeView(symptom: symptom)
        }
    }

    private func savedEpisodeRow(_ episode: SymptomEpisode) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(symptomName(for: episode))

            Text(episodeSummary(episode))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func symptomName(for episode: SymptomEpisode) -> String {
        symptoms.first { $0.id == episode.symptomDefinitionID }?.name ?? "Archived Symptom"
    }

    private func episodeSummary(_ episode: SymptomEpisode) -> String {
        let severity = episode.initialRating(in: changes)?.severity ?? 0
        let timestamp = episode.startDate.formatted(date: .abbreviated, time: .shortened)

        return "\(timestamp) · \(severityLabel(severity))"
    }
}

struct SymptomEpisodeDetailView: View {
    @Query private var allChanges: [SymptomChange]
    @Environment(\.modelContext) private var modelContext

    let episode: SymptomEpisode
    let symptomName: String

    @State private var markerError: String?

    var body: some View {
        List {
            Section("Summary") {
                LabeledContent(
                    "Recorded",
                    value: episode.startDate.formatted(date: .abbreviated, time: .shortened)
                )
                LabeledContent("Severity", value: severityLabel(initialSeverity))
                if let endDate = episode.endDate {
                    LabeledContent("Ended", value: endDate.formatted(date: .abbreviated, time: .shortened))
                }
            }

            if !previousUpdates.isEmpty {
                Section("Earlier Updates") {
                    ForEach(previousUpdates) { change in
                        VStack(alignment: .leading, spacing: 3) {
                            LabeledContent(
                                change.timestamp.formatted(date: .abbreviated, time: .shortened),
                                value: severityLabel(change.severity)
                            )
                            if let note = change.note {
                                Text(note)
                                    .font(.subheadline)
                            }
                        }
                    }
                }
            }

            if let notes = episode.notes {
                Section("Note") {
                    Text(notes)
                    Toggle("Include in Next Report", isOn: reportMarkerBinding)
                }
            }
        }
        .navigationTitle(symptomName)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Unable to Save", isPresented: markerErrorIsPresented) {
            Button("OK") { markerError = nil }
        } message: {
            Text(markerError ?? "The report marker could not be saved.")
        }
    }

    private var changes: [SymptomChange] {
        allChanges
            .filter { $0.episodeID == episode.id }
            .sorted { $0.timestamp < $1.timestamp }
    }

    private var initialChange: SymptomChange? {
        episode.initialRating(in: changes)
    }

    private var initialSeverity: Int {
        initialChange?.severity ?? 0
    }

    private var previousUpdates: [SymptomChange] {
        let rating = initialChange
        return changes.filter { $0.id != rating?.id || $0.note != nil }
    }

    private var reportMarkerBinding: Binding<Bool> {
        Binding(
            get: { episode.patientMarkedForReport },
            set: { newValue in
                episode.patientMarkedForReport = newValue
                episode.modifiedAt = .now
                do {
                    try modelContext.save()
                } catch {
                    modelContext.rollback()
                    markerError = "The report marker could not be saved. Please try again."
                }
            }
        )
    }

    private var markerErrorIsPresented: Binding<Bool> {
        Binding(
            get: { markerError != nil },
            set: { if !$0 { markerError = nil } }
        )
    }
}

private func severityLabel(_ severity: Int) -> String {
    switch severity {
    case 1: "Mild"
    case 2: "Moderate"
    case 3: "Severe"
    default: "Unknown"
    }
}

@MainActor
enum SymptomEntryPersistence {
    @discardableResult
    static func create(
        in context: ModelContext,
        symptomID: UUID,
        timestamp: Date = .now,
        severity: Int,
        notes: String? = nil,
        patientMarkedForReport: Bool = false
    ) -> SymptomEpisode {
        let hasNote = !(notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let entry = SymptomEpisode(
            symptomDefinitionID: symptomID,
            startDate: timestamp,
            notes: hasNote ? notes : nil
        )
        entry.patientMarkedForReport = hasNote && patientMarkedForReport
        context.insert(entry)
        context.insert(SymptomChange(episodeID: entry.id, timestamp: timestamp, severity: severity))
        return entry
    }
}

struct NewSymptomEpisodeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let symptom: SymptomDefinition
    private let isHistoricalEntry: Bool

    @AppStorage("saveCompatibleSymptomsToAppleHealth") private var saveCompatibleSymptoms = false
    @StateObject private var healthKit = HealthKitService()
    @State private var severity: Int?
    @State private var historicalTimestamp: Date
    @State private var notes = ""
    @State private var patientMarkedForReport = false
    @State private var presentedAlert: EpisodeAlert?
    @State private var isSaving = false
    @FocusState private var notesAreFocused: Bool

    init(symptom: SymptomDefinition, initialDate: Date? = nil) {
        self.symptom = symptom
        isHistoricalEntry = initialDate != nil
        _historicalTimestamp = State(initialValue: initialDate ?? .now)
    }

    var body: some View {
        Form {
            Section("Symptom") {
                Text(symptom.name)
            }

            Section {
                SeverityChoiceGrid(selection: $severity)
            } footer: {
                Text("Choose one severity. No value is selected automatically.")
            }

            if isHistoricalEntry {
                Section("Time") {
                    DatePicker(
                        "Recorded",
                        selection: $historicalTimestamp,
                        in: ...Date.now,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }
            }

            Section("Optional Note") {
                TextField("Add a note", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
                    .textInputAutocapitalization(.sentences)
                    .focused($notesAreFocused)

                Toggle("Include in Next Report", isOn: $patientMarkedForReport)
                    .disabled(notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("New Symptom Entry")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save()
                }
                .disabled(severity == nil || isSaving)
            }

            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    notesAreFocused = false
                }
            }
        }
        .alert(item: $presentedAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK")) {
                    if alert.dismissesForm {
                        dismiss()
                    }
                }
            )
        }
    }

    private func save() {
        guard let severity, !isSaving else { return }
        isSaving = true

        let timestamp = isHistoricalEntry ? historicalTimestamp : .now
        let entry = SymptomEntryPersistence.create(
            in: modelContext,
            symptomID: symptom.id,
            timestamp: timestamp,
            severity: severity,
            notes: notes,
            patientMarkedForReport: patientMarkedForReport
        )

        do {
            try modelContext.save()
            if saveCompatibleSymptoms, let healthKitMapping {
                Task {
                    let result = await healthKit.saveSymptom(
                        episodeID: entry.id,
                        timestamp: timestamp,
                        severity: severity,
                        mapping: healthKitMapping
                    )
                    presentedAlert = appleHealthAlert(for: result)
                }
            } else {
                presentedAlert = EpisodeAlert(
                    title: "Symptom Saved",
                    message: "The symptom entry was saved on this iPhone.",
                    dismissesForm: true
                )
            }
        } catch {
            modelContext.rollback()
            isSaving = false
            presentedAlert = EpisodeAlert(
                title: "Unable to Save",
                message: "The symptom entry could not be saved. Please try again.",
                dismissesForm: false
            )
        }
    }

    private var healthKitMapping: HealthKitSymptomMapping? {
        HealthKitSymptomMapping.mapping(
            forLocalName: symptom.name,
            isBuiltIn: symptom.isBuiltIn
        )
    }

    private func appleHealthAlert(for result: HealthKitWriteResult) -> EpisodeAlert {
        switch result {
        case .saved:
            EpisodeAlert(
                title: "Symptom Saved",
                message: "The \(symptom.name) entry was saved on this iPhone and to Apple Health.",
                dismissesForm: true
            )
        case .alreadyExists:
            EpisodeAlert(
                title: "Symptom Saved",
                message: "The \(symptom.name) entry was saved locally. Its Apple Health record already exists.",
                dismissesForm: true
            )
        case .notAuthorized:
            EpisodeAlert(
                title: "Saved Locally Only",
                message: "The \(symptom.name) entry was saved on this iPhone. Apple Health write access is disabled for this symptom.",
                dismissesForm: true
            )
        case .unavailable, .failed:
            EpisodeAlert(
                title: "Saved Locally Only",
                message: "The \(symptom.name) entry was saved on this iPhone. Saving to Apple Health failed.",
                dismissesForm: true
            )
        }
    }
}

private struct SeverityChoiceGrid: View {
    @Binding var selection: Int?

    private let choices = [("Mild", 1), ("Moderate", 2), ("Severe", 3)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], spacing: 8) {
            ForEach(choices, id: \.1) { label, value in
                Button {
                    selection = value
                } label: {
                    Text(label)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(SeverityChoiceButtonStyle(isSelected: selection == value))
                .accessibilityAddTraits(selection == value ? .isSelected : [])
                .accessibilityHint("Sets severity to \(label)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Severity")
    }
}

private struct SeverityChoiceButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isSelected ? Color.white : Color.accentColor)
            .background(
                isSelected ? Color.accentColor : Color.accentColor.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private struct EpisodeAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let dismissesForm: Bool
}
