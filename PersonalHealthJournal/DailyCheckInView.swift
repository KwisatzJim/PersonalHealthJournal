import SwiftData
import SwiftUI

@MainActor
final class DailyCheckInDraft: ObservableObject {
    @Published var selectedDate = Date.now
    @Published var mood: Int?
    @Published var anxiety: Int?
    @Published var energy: Int?
    @Published var irritability: Int?
    @Published var overwhelmed: Int?
    @Published var motivation: Int?
    @Published var functionalImpact: Int?
    @Published var mentalEffortTolerance: Int?
    @Published var notes = ""
    @Published var patientMarkedForReport = false
    // A missing key means "Not Answered"; zero means explicitly "None."
    @Published var symptomSeverities: [UUID: Int] = [:]
    @Published var editingRecordID: UUID?
    var isLoaded = false

    func clear() {
        selectedDate = .now
        mood = nil
        anxiety = nil
        energy = nil
        irritability = nil
        overwhelmed = nil
        motivation = nil
        functionalImpact = nil
        mentalEffortTolerance = nil
        notes = ""
        patientMarkedForReport = false
        symptomSeverities = [:]
        editingRecordID = nil
        isLoaded = false
    }
}

struct DailyCheckInView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \DailyCheckIn.entryDate) private var records: [DailyCheckIn]
    @Query(sort: \SymptomDefinition.sortOrder) private var symptoms: [SymptomDefinition]
    @Query private var symptomObservations: [DailySymptomObservation]
    @Query private var reportMarkers: [PatientReportMarker]

    @ObservedObject var draft: DailyCheckInDraft
    let initialDate: Date?
    @AppStorage("saveOverallMoodToAppleHealth") private var saveOverallMood = false
    @StateObject private var healthKit = HealthKitService()
    @State private var hasAppliedInitialDate = false
    @State private var presentedAlert: PresentedAlert?
    @State private var showingOtherSymptoms = false
    @State private var isSavingToAppleHealth = false
    @State private var isSaving = false
    @FocusState private var notesAreFocused: Bool

    init(draft: DailyCheckInDraft, initialDate: Date? = nil) {
        self.draft = draft
        self.initialDate = initialDate
    }

    var body: some View {
        Form {
            Section("Date") {
                DatePicker(
                    "Check-In Date",
                    selection: $draft.selectedDate,
                    in: ...Date.now,
                    displayedComponents: .date
                )

                if draft.editingRecordID != nil {
                    Label("Editing saved check-in", systemImage: "pencil.circle")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                OptionalRatingPicker(
                    title: "Overall Mood",
                    selection: $draft.mood,
                    options: RatingOptions.mood
                )

                OptionalRatingPicker(
                    title: "Anxiety",
                    selection: $draft.anxiety,
                    options: RatingOptions.severity
                )

                OptionalRatingPicker(
                    title: "Energy",
                    selection: $draft.energy,
                    options: RatingOptions.energy
                )

                OptionalRatingPicker(
                    title: "Irritability",
                    selection: $draft.irritability,
                    options: RatingOptions.severity
                )

                OptionalRatingPicker(
                    title: "Feeling Overwhelmed",
                    selection: $draft.overwhelmed,
                    options: RatingOptions.severity
                )

                OptionalRatingPicker(
                    title: "Motivation / Interest",
                    selection: $draft.motivation,
                    options: RatingOptions.mood
                )
            } header: {
                Text("Mood and Mental State")
            } footer: {
                Text("Every field is optional. Unanswered fields remain unrecorded.")
            }

            Section {
                OptionalRatingPicker(
                    title: "Impact on Normal Activities",
                    selection: $draft.functionalImpact,
                    options: RatingOptions.functionalImpact
                )

                OptionalRatingPicker(
                    title: "Mental Effort Tolerance",
                    selection: $draft.mentalEffortTolerance,
                    options: RatingOptions.mentalEffortTolerance
                )
            } header: {
                Text("Daily Functioning")
            } footer: {
                Text("Mental-effort tolerance means how long you could sustain concentration or other demanding thinking today.")
            }

            Section {
                ForEach(favoriteSymptoms) { symptom in
                    SymptomSeverityPicker(
                        symptom: symptom,
                        selection: symptomSeverityBinding(for: symptom)
                    )
                }

                if favoriteSymptoms.isEmpty {
                    Text("Choose favorites in Settings → Symptoms.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Favorite Symptoms")
            } footer: {
                Text("Not Answered is different from explicitly choosing None.")
            }

            if !otherSymptoms.isEmpty {
                Section {
                    DisclosureGroup("Show Other Symptoms", isExpanded: $showingOtherSymptoms) {
                        ForEach(otherSymptoms) { symptom in
                            SymptomSeverityPicker(
                                symptom: symptom,
                                selection: symptomSeverityBinding(for: symptom)
                            )
                        }
                    }
                }
            }

            Section {
                TextField("Add optional notes", text: $draft.notes, axis: .vertical)
                    .lineLimit(4...10)
                    .textInputAutocapitalization(.sentences)
                    .focused($notesAreFocused)

                Toggle("Include in Next Report", isOn: $draft.patientMarkedForReport)
                    .disabled(draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Notes")
            } footer: {
                Text("You can type or use the microphone on the iPhone keyboard for dictation.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Daily Check-In")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save()
                }
                .disabled(isSaving || isSavingToAppleHealth)
            }

            ToolbarItemGroup(placement: .keyboard) {
                Spacer()

                Button("Done") {
                    notesAreFocused = false
                }
            }
        }
        .onAppear {
            if let initialDate, !hasAppliedInitialDate {
                draft.selectedDate = initialDate
                draft.isLoaded = false
                hasAppliedInitialDate = true
            }

            if !draft.isLoaded {
                loadRecord()
            }
        }
        .onChange(of: draft.selectedDate) {
            loadRecord()
        }
        .alert(item: $presentedAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK")) {
                    if alert.returnsHome {
                        draft.clear()
                        dismiss()
                    }
                }
            )
        }
    }

    private func loadRecord() {
        let record = record(for: draft.selectedDate)

        draft.editingRecordID = record?.id
        draft.mood = record?.mood
        draft.anxiety = record?.anxiety
        draft.energy = record?.energy
        draft.irritability = record?.irritability
        draft.overwhelmed = record?.overwhelmed
        draft.motivation = record?.motivation
        draft.functionalImpact = record?.functionalImpact
        draft.mentalEffortTolerance = record?.mentalEffortTolerance
        draft.notes = record?.notes ?? ""
        draft.patientMarkedForReport = record.map {
            reportMarker(recordType: "dailyCheckIn", recordID: $0.id) != nil
        } ?? false
        if let record {
            draft.symptomSeverities = Dictionary(
                uniqueKeysWithValues: symptomObservations
                    .filter { $0.checkInID == record.id }
                    .map { ($0.symptomDefinitionID, $0.severity) }
            )
        } else {
            draft.symptomSeverities = [:]
        }
        draft.isLoaded = true
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        let existingRecord = record(for: draft.selectedDate)
        let checkIn = existingRecord ?? DailyCheckIn(
            entryDate: Calendar.autoupdatingCurrent.startOfDay(for: draft.selectedDate)
        )

        checkIn.mood = draft.mood
        checkIn.anxiety = draft.anxiety
        checkIn.energy = draft.energy
        checkIn.irritability = draft.irritability
        checkIn.overwhelmed = draft.overwhelmed
        checkIn.motivation = draft.motivation
        checkIn.functionalImpact = draft.functionalImpact
        checkIn.mentalEffortTolerance = draft.mentalEffortTolerance
        checkIn.notes = draft.notes.isEmpty ? nil : draft.notes
        checkIn.modifiedAt = .now

        if existingRecord == nil {
            modelContext.insert(checkIn)
        }

        synchronizeSymptomObservations(for: checkIn)
        synchronizeReportMarker(for: checkIn)

        do {
            try modelContext.save()
            if saveOverallMood, let mood = draft.mood {
                isSavingToAppleHealth = true
                Task {
                    let result = await healthKit.saveStateOfMind(
                        checkInID: checkIn.id,
                        timestamp: checkIn.entryDate,
                        mood: mood
                    )
                    isSavingToAppleHealth = false
                    presentedAlert = stateOfMindAlert(for: result)
                }
            } else {
                presentedAlert = PresentedAlert(
                    title: "Check-In Saved",
                    message: "Your check-in was saved on this iPhone.",
                    returnsHome: true
                )
            }
        } catch {
            modelContext.rollback()
            isSaving = false
            presentedAlert = PresentedAlert(
                title: "Unable to Save",
                message: "The check-in could not be saved. Please try again.",
                returnsHome: false
            )
        }
    }

    private func stateOfMindAlert(for result: HealthKitWriteResult) -> PresentedAlert {
        switch result {
        case .saved:
            PresentedAlert(
                title: "Check-In Saved",
                message: "Your check-in was saved locally, and Overall Mood was copied to Apple Health State of Mind.",
                returnsHome: true
            )
        case .alreadyExists:
            PresentedAlert(
                title: "Check-In Saved",
                message: "Your local check-in was updated. Its existing Apple Health State of Mind record was left unchanged, so no duplicate was created.",
                returnsHome: true
            )
        case .notAuthorized:
            PresentedAlert(
                title: "Saved Locally Only",
                message: "Your check-in was saved locally, but State of Mind write access is not enabled.",
                returnsHome: true
            )
        case .unavailable, .failed:
            PresentedAlert(
                title: "Saved Locally Only",
                message: "Your check-in was saved locally, but Overall Mood could not be copied to Apple Health.",
                returnsHome: true
            )
        }
    }

    private func record(for date: Date) -> DailyCheckIn? {
        records.first {
            Calendar.autoupdatingCurrent.isDate($0.entryDate, inSameDayAs: date)
        }
    }

    private var favoriteSymptoms: [SymptomDefinition] {
        symptoms.filter { $0.isActive && $0.isFavorite }
    }

    private var otherSymptoms: [SymptomDefinition] {
        symptoms.filter { $0.isActive && !$0.isFavorite }
    }

    private func symptomSeverityBinding(for symptom: SymptomDefinition) -> Binding<Int?> {
        Binding(
            get: { draft.symptomSeverities[symptom.id] },
            set: { draft.symptomSeverities[symptom.id] = $0 }
        )
    }

    private func synchronizeSymptomObservations(for checkIn: DailyCheckIn) {
        let existing = symptomObservations.filter { $0.checkInID == checkIn.id }

        for observation in existing {
            guard let severity = draft.symptomSeverities[observation.symptomDefinitionID] else {
                modelContext.delete(observation)
                continue
            }

            observation.severity = severity
            observation.modifiedAt = .now
        }

        let existingSymptomIDs = Set(existing.map(\.symptomDefinitionID))
        for (symptomID, severity) in draft.symptomSeverities
        where !existingSymptomIDs.contains(symptomID) {
            modelContext.insert(
                DailySymptomObservation(
                    checkInID: checkIn.id,
                    symptomDefinitionID: symptomID,
                    severity: severity
                )
            )
        }
    }

    private func reportMarker(recordType: String, recordID: UUID) -> PatientReportMarker? {
        reportMarkers.first { $0.recordType == recordType && $0.recordID == recordID }
    }

    private func synchronizeReportMarker(for checkIn: DailyCheckIn) {
        let existing = reportMarker(recordType: "dailyCheckIn", recordID: checkIn.id)
        let shouldMark = !draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.patientMarkedForReport

        if shouldMark && existing == nil {
            modelContext.insert(PatientReportMarker(recordType: "dailyCheckIn", recordID: checkIn.id))
        } else if !shouldMark, let existing {
            modelContext.delete(existing)
        }
    }
}

private struct RatingOption: Identifiable {
    let value: Int
    let label: String

    var id: Int { value }
}

private enum RatingOptions {
    static let mood = [
        RatingOption(value: 1, label: "Very Low"),
        RatingOption(value: 2, label: "Low"),
        RatingOption(value: 3, label: "Neutral"),
        RatingOption(value: 4, label: "Good"),
        RatingOption(value: 5, label: "Very Good")
    ]

    static let severity = [
        RatingOption(value: 0, label: "None"),
        RatingOption(value: 1, label: "Mild"),
        RatingOption(value: 2, label: "Moderate"),
        RatingOption(value: 3, label: "Severe")
    ]

    static let energy = [
        RatingOption(value: 1, label: "Very Low"),
        RatingOption(value: 2, label: "Low"),
        RatingOption(value: 3, label: "Moderate"),
        RatingOption(value: 4, label: "High"),
        RatingOption(value: 5, label: "Very High")
    ]

    static let functionalImpact = [
        RatingOption(value: 0, label: "None"),
        RatingOption(value: 1, label: "A little"),
        RatingOption(value: 2, label: "Moderately"),
        RatingOption(value: 3, label: "A lot"),
        RatingOption(value: 4, label: "Unable to do normal activities")
    ]

    static let mentalEffortTolerance = [
        RatingOption(value: 0, label: "Normal"),
        RatingOption(value: 1, label: "Some difficulty"),
        RatingOption(value: 2, label: "Significant difficulty"),
        RatingOption(value: 3, label: "Had to stop activity")
    ]
}

private struct OptionalRatingPicker: View {
    let title: String
    @Binding var selection: Int?
    let options: [RatingOption]

    var body: some View {
        Picker(title, selection: $selection) {
            Text("Not Answered")
                .tag(Int?.none)

            ForEach(options) { option in
                Text(option.label)
                    .tag(Int?.some(option.value))
            }
        }
        .pickerStyle(.menu)
        .accessibilityValue(selectedLabel)
        .accessibilityHint("Optional. Double-tap to choose a value.")
    }

    private var selectedLabel: String {
        guard let selection else { return "Not Answered" }
        return options.first { $0.value == selection }?.label ?? "Selected"
    }
}

private struct SymptomSeverityPicker: View {
    let symptom: SymptomDefinition
    @Binding var selection: Int?

    var body: some View {
        OptionalRatingPicker(
            title: symptom.name,
            selection: $selection,
            options: RatingOptions.severity
        )
    }
}

private struct PresentedAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let returnsHome: Bool
}
