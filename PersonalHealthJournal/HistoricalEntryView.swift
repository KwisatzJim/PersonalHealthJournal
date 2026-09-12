import SwiftData
import SwiftUI

struct HistoricalEntryView: View {
    private enum PresentedForm: String, Identifiable {
        case checkIn
        case medicationEvent
        case contextEvent
        case journalNote

        var id: Self { self }
    }

    @Query(sort: \Medication.name) private var medications: [Medication]
    @ObservedObject var dailyCheckInDraft: DailyCheckInDraft

    @State private var selectedDate = Calendar.autoupdatingCurrent.date(
        byAdding: .day,
        value: -1,
        to: .now
    ) ?? .now
    @State private var selectedMedicationID: UUID?
    @State private var presentedForm: PresentedForm?

    var body: some View {
        List {
            Section {
                DatePicker(
                    "Entry Date",
                    selection: $selectedDate,
                    in: ...Date.now,
                    displayedComponents: .date
                )
                .font(.headline)
            } header: {
                Text("Date for New Entries")
            } footer: {
                Text("This date stays selected while you add several entries.")
            }

            Section("Add for This Date") {
                NavigationLink {
                    HistoricalAIImportView(initialDate: selectedDate)
                } label: {
                    Label("Import Notes Log with AI", systemImage: "sparkles")
                }

                Button("Daily Check-In", systemImage: "checkmark.circle") {
                    presentedForm = .checkIn
                }

                NavigationLink {
                    HistoricalSymptomPicker(initialDate: selectedTimestamp)
                } label: {
                    Label("Symptom", systemImage: "waveform.path.ecg")
                }

                Button("Context / Life Event", systemImage: "calendar.badge.exclamationmark") {
                    presentedForm = .contextEvent
                }

                Button("Journal Note", systemImage: "note.text") {
                    presentedForm = .journalNote
                }
            }

            Section {
                if medications.isEmpty {
                    Text("Add a medication in Settings before recording a medication event.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Medication", selection: $selectedMedicationID) {
                        Text("Choose Medication").tag(UUID?.none)
                        ForEach(medications) { medication in
                            Text(medication.name).tag(UUID?.some(medication.id))
                        }
                    }

                    Button("Medication Event", systemImage: "cross.case") {
                        presentedForm = .medicationEvent
                    }
                    .disabled(selectedMedication == nil)
                }
            } header: {
                Text("Medication")
            }

            Section {
                Label(
                    "After saving, choose another entry type to continue adding records for \(selectedDate.formatted(date: .abbreviated, time: .omitted)).",
                    systemImage: "arrow.triangle.2.circlepath"
                )
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Historical Entry")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $presentedForm) { form in
            switch form {
            case .checkIn:
                NavigationStack {
                    DailyCheckInView(
                        draft: dailyCheckInDraft,
                        initialDate: selectedDate
                    )
                }
            case .medicationEvent:
                if let selectedMedication {
                    MedicationEventEditorView(
                        medication: selectedMedication,
                        initialDate: selectedTimestamp
                    )
                }
            case .contextEvent:
                JournalEventEditorView(initialDate: selectedTimestamp)
            case .journalNote:
                HistoricalJournalNoteEditor(selectedDate: selectedDate)
            }
        }
    }

    private var selectedMedication: Medication? {
        guard let selectedMedicationID else { return nil }
        return medications.first { $0.id == selectedMedicationID }
    }

    private var selectedTimestamp: Date {
        let calendar = Calendar.autoupdatingCurrent
        let currentComponents = calendar.dateComponents([.hour, .minute], from: .now)
        return calendar.date(
            bySettingHour: currentComponents.hour ?? 12,
            minute: currentComponents.minute ?? 0,
            second: 0,
            of: selectedDate
        ) ?? selectedDate
    }
}

private struct HistoricalSymptomPicker: View {
    @Query(sort: \SymptomDefinition.sortOrder) private var symptoms: [SymptomDefinition]
    let initialDate: Date

    var body: some View {
        List(activeSymptoms) { symptom in
            NavigationLink(symptom.name) {
                NewSymptomEpisodeView(symptom: symptom, initialDate: initialDate)
            }
        }
        .navigationTitle("Choose Symptom")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var activeSymptoms: [SymptomDefinition] {
        symptoms.filter(\.isActive)
    }
}

private struct HistoricalJournalNoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var checkIns: [DailyCheckIn]
    @Query private var reportMarkers: [PatientReportMarker]

    let selectedDate: Date

    @State private var notes = ""
    @State private var includeInNextReport = false
    @State private var errorMessage: String?
    @State private var hasLoaded = false
    @FocusState private var notesAreFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Date") {
                    LabeledContent(
                        "Journal Date",
                        value: selectedDate.formatted(date: .abbreviated, time: .omitted)
                    )
                }

                Section("Note") {
                    TextField("Journal note", text: $notes, axis: .vertical)
                        .lineLimit(5...12)
                        .focused($notesAreFocused)

                    Toggle("Include in Next Report", isOn: $includeInNextReport)
                        .disabled(trimmedNotes.isEmpty)
                }
            }
            .navigationTitle("Journal Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(trimmedNotes.isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { notesAreFocused = false }
                }
            }
            .onAppear { loadExistingNote() }
            .alert("Unable to Save", isPresented: showingError) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "The journal note could not be saved.")
            }
        }
    }

    private var trimmedNotes: String {
        notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var existingCheckIn: DailyCheckIn? {
        checkIns.first {
            Calendar.autoupdatingCurrent.isDate($0.entryDate, inSameDayAs: selectedDate)
        }
    }

    private var showingError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func loadExistingNote() {
        guard !hasLoaded else { return }
        notes = existingCheckIn?.notes ?? ""
        if let id = existingCheckIn?.id {
            includeInNextReport = reportMarkers.contains {
                $0.recordType == "dailyCheckIn" && $0.recordID == id
            }
        }
        hasLoaded = true
    }

    private func save() {
        let checkIn = existingCheckIn ?? DailyCheckIn(
            entryDate: Calendar.autoupdatingCurrent.startOfDay(for: selectedDate)
        )
        checkIn.notes = trimmedNotes
        checkIn.modifiedAt = .now
        if existingCheckIn == nil {
            modelContext.insert(checkIn)
        }

        let marker = reportMarkers.first {
            $0.recordType == "dailyCheckIn" && $0.recordID == checkIn.id
        }
        if includeInNextReport && marker == nil {
            modelContext.insert(PatientReportMarker(recordType: "dailyCheckIn", recordID: checkIn.id))
        } else if !includeInNextReport, let marker {
            modelContext.delete(marker)
        }

        do {
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "The journal note could not be saved. Please try again."
        }
    }
}
