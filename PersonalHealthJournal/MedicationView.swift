import SwiftData
import SwiftUI

struct MedicationListView: View {
    @Query(sort: \Medication.name) private var medications: [Medication]
    @State private var showingNewMedication = false

    var body: some View {
        List {
            if medications.isEmpty {
                ContentUnavailableView(
                    "No Medications",
                    systemImage: "pills",
                    description: Text("Add a medication to begin recording its history.")
                )
            } else {
                ForEach(medications) { medication in
                    NavigationLink {
                        MedicationDetailView(medication: medication)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(medication.name)
                            Text(medication.isActive ? "Active" : "Inactive")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Medications")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Medication", systemImage: "plus") {
                    showingNewMedication = true
                }
            }
        }
        .sheet(isPresented: $showingNewMedication) {
            MedicationEditorView()
        }
    }
}

private struct MedicationEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var name = ""
    @State private var notes = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Medication name", text: $name)

                TextField("Optional notes", text: $notes, axis: .vertical)
                    .lineLimit(3...8)

            }
            .navigationTitle("New Medication")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(trimmedName.isEmpty)
                }
            }
            .alert("Unable to Save", isPresented: showError) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "The medication could not be saved.")
            }
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func save() {
        let medication = Medication(
            name: trimmedName,
            notes: notes.isEmpty ? nil : notes
        )
        modelContext.insert(medication)

        do {
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "The medication could not be saved. Please try again."
        }
    }
}

private struct MedicationDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var allDosePeriods: [MedicationDosePeriod]
    @Query private var allEvents: [MedicationEvent]

    let medication: Medication

    @State private var showingHistoricalDose = false
    @State private var showingDoseChange = false
    @State private var showingEvent = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("Medication") {
                Toggle("Active", isOn: activeBinding)

                if let notes = medication.notes {
                    Text(notes)
                }
            }

            Section {
                if dosePeriods.isEmpty {
                    Text("No dose history recorded.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(dosePeriods) { period in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(period.doseText)
                            if !period.frequencyText.isEmpty {
                                Text(period.frequencyText)
                                    .font(.subheadline)
                            }
                            Text(dateRange(for: period))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button("Add Historical Dose Period") {
                    showingHistoricalDose = true
                }

                Button("Record Dose Change") {
                    showingDoseChange = true
                }
            } header: {
                Text("Dose History")
            } footer: {
                Text("Recording a dose change closes the current period and creates a new one. Earlier doses are never overwritten.")
            }

            Section {
                if events.isEmpty {
                    Text("No medication events recorded.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(events) { event in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(MedicationEventType.label(for: event.eventType))
                            Text(event.timestamp.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let notes = event.notes {
                                Text(notes)
                                    .font(.subheadline)
                            }
                        }
                    }
                }

                Button("Record Medication Event") {
                    showingEvent = true
                }
            } header: {
                Text("Events")
            }
        }
        .navigationTitle(medication.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingHistoricalDose) {
            DosePeriodEditorView(medication: medication, recordsDoseChange: false)
        }
        .sheet(isPresented: $showingDoseChange) {
            DosePeriodEditorView(medication: medication, recordsDoseChange: true)
        }
        .sheet(isPresented: $showingEvent) {
            MedicationEventEditorView(medication: medication)
        }
        .alert("Unable to Save", isPresented: showError) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The medication could not be updated.")
        }
    }

    private var dosePeriods: [MedicationDosePeriod] {
        allDosePeriods
            .filter { $0.medicationID == medication.id }
            .sorted { $0.startDate > $1.startDate }
    }

    private var events: [MedicationEvent] {
        allEvents
            .filter { $0.medicationID == medication.id }
            .sorted { $0.timestamp > $1.timestamp }
    }

    private var activeBinding: Binding<Bool> {
        Binding(
            get: { medication.isActive },
            set: { newValue in
                medication.isActive = newValue
                medication.modifiedAt = .now
                saveMedicationChange()
            }
        )
    }

    private var showError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func dateRange(for period: MedicationDosePeriod) -> String {
        let start = period.startDate.formatted(date: .abbreviated, time: .omitted)
        let end = period.endDate?.formatted(date: .abbreviated, time: .omitted) ?? "present"
        return "\(start) – \(end)"
    }

    private func saveMedicationChange() {
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            errorMessage = "The medication could not be updated. Please try again."
        }
    }
}

private struct DosePeriodEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var allDosePeriods: [MedicationDosePeriod]

    let medication: Medication
    let recordsDoseChange: Bool

    @State private var doseText = ""
    @State private var frequencyText = ""
    @State private var startDate = Date.now
    @State private var hasEndDate = false
    @State private var endDate = Date.now
    @State private var errorMessage: String?
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Dose") {
                    TextField("Dose, for example 50 mg", text: $doseText)
                    TextField("Frequency, for example once daily", text: $frequencyText)
                }

                Section("Dates") {
                    DatePicker("Started", selection: $startDate, displayedComponents: .date)

                    if !recordsDoseChange {
                        Toggle("Has End Date", isOn: $hasEndDate)
                        if hasEndDate {
                            DatePicker(
                                "Ended",
                                selection: $endDate,
                                in: startDate...,
                                displayedComponents: .date
                            )
                        }
                    }
                }
            }
            .navigationTitle(recordsDoseChange ? "Record Dose Change" : "Historical Dose")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(trimmedDose.isEmpty || isSaving)
                }
            }
            .onChange(of: startDate) {
                if endDate < startDate {
                    endDate = startDate
                }
            }
            .alert("Unable to Save", isPresented: showError) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "The dose period could not be saved.")
            }
        }
    }

    private var trimmedDose: String {
        doseText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func save() {
        guard !isSaving else { return }
        let proposedEnd = recordsDoseChange || !hasEndDate ? nil : endDate
        let periodsRemainingAfterAutomaticClose = allDosePeriods.filter {
            !(recordsDoseChange && $0.medicationID == medication.id
                && $0.endDate == nil && $0.startDate < startDate)
        }
        guard !DataIntegrityRules.hasOverlappingDosePeriod(
            medicationID: medication.id,
            start: startDate,
            end: proposedEnd,
            periods: periodsRemainingAfterAutomaticClose
        ) else {
            errorMessage = "This medication already has a dose period during those dates. Edit the existing period instead."
            return
        }
        isSaving = true
        if recordsDoseChange {
            let calendar = Calendar.autoupdatingCurrent
            let precedingDay = calendar.date(byAdding: .day, value: -1, to: startDate)

            for period in allDosePeriods
            where period.medicationID == medication.id &&
                period.endDate == nil &&
                period.startDate < startDate {
                period.endDate = precedingDay
                period.modifiedAt = .now
            }
        }

        modelContext.insert(
            MedicationDosePeriod(
                medicationID: medication.id,
                doseText: trimmedDose,
                frequencyText: frequencyText.trimmingCharacters(in: .whitespacesAndNewlines),
                startDate: startDate,
                endDate: proposedEnd
            )
        )
        medication.modifiedAt = .now

        do {
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            isSaving = false
            errorMessage = "The dose period could not be saved. Please try again."
        }
    }
}

private enum MedicationEventType: String, CaseIterable, Identifiable {
    case missedDose
    case lateDose
    case prnDose
    case medicationStarted
    case medicationStopped
    case doseChanged
    case suspectedSideEffect

    var id: Self { self }

    var label: String {
        switch self {
        case .missedDose: "Missed Dose"
        case .lateDose: "Dose Taken Late"
        case .prnDose: "PRN / As-Needed Dose"
        case .medicationStarted: "Medication Started"
        case .medicationStopped: "Medication Stopped"
        case .doseChanged: "Dose Changed"
        case .suspectedSideEffect: "Suspected Side Effect"
        }
    }

    static func label(for rawValue: String) -> String {
        Self(rawValue: rawValue)?.label ?? "Medication Event"
    }
}

struct MedicationEventEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let medication: Medication

    @State private var eventType = MedicationEventType.missedDose
    @State private var timestamp: Date
    @State private var notes = ""
    @State private var patientMarkedForReport = false
    @State private var errorMessage: String?

    init(medication: Medication, initialDate: Date? = nil) {
        self.medication = medication
        _timestamp = State(initialValue: initialDate ?? .now)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Event", selection: $eventType) {
                    ForEach(MedicationEventType.allCases) { type in
                        Text(type.label).tag(type)
                    }
                }

                DatePicker(
                    "Date and Time",
                    selection: $timestamp,
                    in: ...Date.now,
                    displayedComponents: [.date, .hourAndMinute]
                )

                TextField("Optional notes", text: $notes, axis: .vertical)
                    .lineLimit(3...8)

                Toggle("Include in Next Report", isOn: $patientMarkedForReport)
            }
            .navigationTitle("Medication Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .alert("Unable to Save", isPresented: showError) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "The medication event could not be saved.")
            }
        }
    }

    private var showError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func save() {
        let event = MedicationEvent(
            medicationID: medication.id,
            eventType: eventType.rawValue,
            timestamp: timestamp,
            notes: notes.isEmpty ? nil : notes
        )
        modelContext.insert(event)
        if patientMarkedForReport {
            modelContext.insert(
                PatientReportMarker(recordType: "medicationEvent", recordID: event.id)
            )
        }
        medication.modifiedAt = .now

        do {
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "The medication event could not be saved. Please try again."
        }
    }
}
