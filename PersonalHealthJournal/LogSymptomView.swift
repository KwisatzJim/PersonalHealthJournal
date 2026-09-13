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

            if searchText.isEmpty && !episodes.isEmpty {
                Section("Saved Episodes") {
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

            Section("Other") {
                ForEach(otherSymptoms) { symptom in
                    symptomLink(symptom)
                }
            }
        }
        .navigationTitle("Log a Symptom")
        .searchable(text: $searchText, prompt: "Search symptoms")
        .overlay {
            if filteredSymptoms.isEmpty {
                ContentUnavailableView.search(text: searchText)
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
        let severity = changes.first {
            $0.episodeID == episode.id && $0.timestamp == episode.startDate
        }?.severity
        let severityLabel = switch severity {
        case 1: "Mild"
        case 2: "Moderate"
        case 3: "Severe"
        default: "Unknown Severity"
        }
        let status = episode.endDate == nil ? "Ongoing" : "Ended"
        let timestamp = episode.startDate.formatted(date: .abbreviated, time: .shortened)

        return "\(timestamp) · \(severityLabel) · \(status)"
    }
}

struct SymptomEpisodeDetailView: View {
    private enum PresentedAction: String, Identifiable {
        case changeSeverity
        case addNote
        case markEnded

        var id: Self { self }
    }

    @Query private var allChanges: [SymptomChange]
    @Environment(\.modelContext) private var modelContext

    let episode: SymptomEpisode
    let symptomName: String

    @State private var presentedAction: PresentedAction?
    @State private var markerError: String?

    var body: some View {
        List {
            Section("Summary") {
                LabeledContent("Status", value: episode.endDate == nil ? "Ongoing" : "Ended")
                LabeledContent("Current Severity", value: severityLabel(currentSeverity))
                LabeledContent("Highest Severity", value: severityLabel(highestSeverity))
                LabeledContent("Duration", value: durationText)
                LabeledContent("Severity Observations", value: "\(severityObservations.count)")
                LabeledContent(
                    "Severity Changes",
                    value: "\(max(0, severityObservations.count - 1))"
                )
            }

            Section("Progression") {
                ForEach(changes) { change in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(change.timestamp.formatted(date: .omitted, time: .shortened))
                            Spacer()
                            Text(severityLabel(change.severity))
                                .foregroundStyle(.secondary)
                        }

                        if let note = change.note {
                            Text(note)
                                .font(.subheadline)
                        }
                    }
                }

                if let endDate = episode.endDate {
                    HStack {
                        Text(endDate.formatted(date: .omitted, time: .shortened))
                        Spacer()
                        Text("Ended")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let notes = episode.notes {
                Section("Episode Note") {
                    Text(notes)
                    Toggle("Include in Next Report", isOn: reportMarkerBinding)
                }
            }

            if episode.endDate == nil {
                Section("Update Episode") {
                    Button("Change Severity") {
                        presentedAction = .changeSeverity
                    }

                    Button("Add Note") {
                        presentedAction = .addNote
                    }

                    Button("Mark Ended", role: .destructive) {
                        presentedAction = .markEnded
                    }
                }
            }
        }
        .navigationTitle(symptomName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $presentedAction) { action in
            switch action {
            case .changeSeverity:
                EpisodeUpdateView(episode: episode, mode: .changeSeverity)
            case .addNote:
                EpisodeUpdateView(
                    episode: episode,
                    mode: .addNote(currentSeverity: currentSeverity)
                )
            case .markEnded:
                EpisodeUpdateView(
                    episode: episode,
                    mode: .markEnded,
                    minimumTimestamp: changes.last?.timestamp ?? episode.startDate
                )
            }
        }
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

    private var currentSeverity: Int {
        changes.last?.severity ?? 0
    }

    private var severityObservations: [SymptomChange] {
        changes.filter { $0.note == nil }
    }

    private var highestSeverity: Int {
        changes.map(\.severity).max() ?? 0
    }

    private var durationText: String {
        let end = episode.endDate ?? .now
        let minutes = max(0, Int(end.timeIntervalSince(episode.startDate) / 60))
        let hours = minutes / 60
        let remainingMinutes = minutes % 60

        if hours == 0 {
            return "\(remainingMinutes) min"
        }

        return "\(hours) hr \(remainingMinutes) min"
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

private enum EpisodeUpdateMode {
    case changeSeverity
    case addNote(currentSeverity: Int)
    case markEnded
}

private struct EpisodeUpdateView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let episode: SymptomEpisode
    let mode: EpisodeUpdateMode
    let minimumTimestamp: Date

    @State private var timestamp = Date.now
    @State private var severity: Int?
    @State private var note = ""
    @State private var errorMessage: String?
    @FocusState private var noteIsFocused: Bool

    init(
        episode: SymptomEpisode,
        mode: EpisodeUpdateMode,
        minimumTimestamp: Date? = nil
    ) {
        self.episode = episode
        self.mode = mode
        self.minimumTimestamp = minimumTimestamp ?? episode.startDate
    }

    var body: some View {
        NavigationStack {
            Form {
                if case .changeSeverity = mode {
                    Section("New Severity") {
                        SeverityChoiceGrid(selection: $severity)
                    }
                }

                Section("Time") {
                    DatePicker(
                        timestampLabel,
                        selection: $timestamp,
                        in: minimumTimestamp...Date.now,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }

                if case .addNote = mode {
                    Section("Note") {
                        TextField("Add a note", text: $note, axis: .vertical)
                            .lineLimit(3...8)
                            .textInputAutocapitalization(.sentences)
                            .focused($noteIsFocused)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .disabled(saveIsDisabled)
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        noteIsFocused = false
                    }
                }
            }
            .alert("Unable to Save", isPresented: showError) {
                Button("OK") {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "The episode could not be updated.")
            }
        }
    }

    private var title: String {
        switch mode {
        case .changeSeverity: "Change Severity"
        case .addNote: "Add Note"
        case .markEnded: "Mark Ended"
        }
    }

    private var timestampLabel: String {
        if case .markEnded = mode {
            return "Ended"
        }

        return "Recorded"
    }

    private var saveIsDisabled: Bool {
        switch mode {
        case .changeSeverity:
            severity == nil
        case .addNote:
            note.isEmpty
        case .markEnded:
            false
        }
    }

    private var showError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func save() {
        switch mode {
        case .changeSeverity:
            guard let severity else { return }
            modelContext.insert(
                SymptomChange(
                    episodeID: episode.id,
                    timestamp: timestamp,
                    severity: severity
                )
            )

        case let .addNote(currentSeverity):
            guard !note.isEmpty else { return }
            modelContext.insert(
                SymptomChange(
                    episodeID: episode.id,
                    timestamp: timestamp,
                    severity: currentSeverity,
                    note: note
                )
            )

        case .markEnded:
            episode.endDate = timestamp
        }

        episode.modifiedAt = .now

        do {
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "The episode could not be updated. Please try again."
        }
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

struct NewSymptomEpisodeView: View {
    private enum EpisodeStatus: String, CaseIterable, Identifiable {
        case happeningNow = "Happening Now"
        case ended = "Already Ended"

        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var allEpisodes: [SymptomEpisode]

    let symptom: SymptomDefinition

    @AppStorage("saveCompatibleSymptomsToAppleHealth") private var saveCompatibleSymptoms = false
    @StateObject private var healthKit = HealthKitService()
    @State private var severity: Int?
    @State private var startDate: Date
    @State private var status = EpisodeStatus.happeningNow
    @State private var endDate: Date
    @State private var notes = ""
    @State private var patientMarkedForReport = false
    @State private var presentedAlert: EpisodeAlert?
    @State private var isSaving = false
    @FocusState private var notesAreFocused: Bool

    init(symptom: SymptomDefinition, initialDate: Date? = nil) {
        self.symptom = symptom
        let date = initialDate ?? .now
        _startDate = State(initialValue: date)
        _endDate = State(initialValue: date)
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

            Section("Time") {
                DatePicker(
                    "Started",
                    selection: $startDate,
                    in: ...Date.now,
                    displayedComponents: [.date, .hourAndMinute]
                )

                Picker("Status", selection: $status) {
                    ForEach(EpisodeStatus.allCases) { status in
                        Text(status.rawValue).tag(status)
                    }
                }

                if status == .ended {
                    DatePicker(
                        "Ended",
                        selection: $endDate,
                        in: startDate...Date.now,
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
        .navigationTitle("New Episode")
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
        .onChange(of: startDate) {
            if endDate < startDate {
                endDate = startDate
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
        let proposedEnd = status == .ended ? endDate : nil
        guard !DataIntegrityRules.hasOverlappingSymptomEpisode(
            symptomID: symptom.id,
            start: startDate,
            end: proposedEnd,
            episodes: allEpisodes
        ) else {
            presentedAlert = EpisodeAlert(
                title: "Overlapping Episode",
                message: "This symptom already has an episode during that time. Edit the existing episode instead.",
                dismissesForm: false
            )
            return
        }
        isSaving = true

        let episode = SymptomEpisode(
            symptomDefinitionID: symptom.id,
            startDate: startDate,
            endDate: proposedEnd,
            notes: notes.isEmpty ? nil : notes
        )
        let initialChange = SymptomChange(
            episodeID: episode.id,
            timestamp: startDate,
            severity: severity
        )
        episode.patientMarkedForReport = !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && patientMarkedForReport

        modelContext.insert(episode)
        modelContext.insert(initialChange)

        do {
            try modelContext.save()
            if saveCompatibleSymptoms, let healthKitMapping {
                Task {
                    let result = await healthKit.saveSymptom(
                        episodeID: episode.id,
                        timestamp: startDate,
                        severity: severity,
                        mapping: healthKitMapping
                    )
                    presentedAlert = appleHealthAlert(for: result)
                }
            } else {
                presentedAlert = EpisodeAlert(
                    title: "Symptom Saved",
                    message: "The symptom episode was saved on this iPhone.",
                    dismissesForm: true
                )
            }
        } catch {
            modelContext.rollback()
            isSaving = false
            presentedAlert = EpisodeAlert(
                title: "Unable to Save",
                message: "The symptom episode could not be saved. Please try again.",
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
                message: "The \(symptom.name) episode was saved on this iPhone and to Apple Health.",
                dismissesForm: true
            )
        case .alreadyExists:
            EpisodeAlert(
                title: "Symptom Saved",
                message: "The \(symptom.name) episode was saved locally. Its Apple Health record already exists, so no duplicate was created.",
                dismissesForm: true
            )
        case .notAuthorized:
            EpisodeAlert(
                title: "Saved Locally Only",
                message: "The \(symptom.name) episode was saved on this iPhone, but Apple Health write access is not enabled for it.",
                dismissesForm: true
            )
        case .unavailable, .failed:
            EpisodeAlert(
                title: "Saved Locally Only",
                message: "The \(symptom.name) episode was saved on this iPhone, but it could not be saved to Apple Health.",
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
