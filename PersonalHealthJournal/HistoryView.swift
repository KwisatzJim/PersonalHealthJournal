import SwiftData
import SwiftUI

struct HistoryView: View {
    private enum DateScope: String, CaseIterable, Identifiable {
        case all = "All Dates"
        case day = "One Day"

        var id: Self { self }
    }

    fileprivate enum HistoryFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case checkIns = "Check-Ins"
        case symptoms = "Symptoms"
        case medications = "Medications"
        case events = "Life Events"
        case assessments = "Assessments"
        case questions = "Appointment Questions"

        var id: Self { self }
    }

    @Environment(\.modelContext) private var modelContext
    @Query private var checkIns: [DailyCheckIn]
    @Query private var observations: [DailySymptomObservation]
    @Query private var symptoms: [SymptomDefinition]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @Query private var medications: [Medication]
    @Query private var dosePeriods: [MedicationDosePeriod]
    @Query private var medicationEvents: [MedicationEvent]
    @Query private var journalEvents: [JournalEvent]
    @Query private var reportMarkers: [PatientReportMarker]

    @ObservedObject var dailyCheckInDraft: DailyCheckInDraft

    @State private var dateScope = DateScope.all
    @State private var selectedDate = Date.now
    @State private var filter = HistoryFilter.all
    @State private var editingItem: HistoryItem?
    @State private var deletingItem: HistoryItem?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Picker("Dates", selection: $dateScope) {
                    ForEach(DateScope.allCases) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)

                if dateScope == .day {
                    HStack {
                        Button("Previous Day", systemImage: "chevron.left") {
                            moveSelectedDate(by: -1)
                        }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)

                        DatePicker(
                            "Date",
                            selection: $selectedDate,
                            in: ...Date.now,
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .frame(maxWidth: .infinity)

                        Button("Next Day", systemImage: "chevron.right") {
                            moveSelectedDate(by: 1)
                        }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(Calendar.autoupdatingCurrent.isDateInToday(selectedDate))
                    }
                    .buttonStyle(.borderless)
                }

                Picker("Filter", selection: $filter) {
                    ForEach(HistoryFilter.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
            }

            if groupedItems.isEmpty {
                ContentUnavailableView(
                    "No History",
                    systemImage: "clock",
                    description: Text(emptyMessage)
                )
            } else {
                ForEach(groupedItems, id: \.date) { group in
                    Section(group.date.formatted(date: .complete, time: .omitted)) {
                        ForEach(group.items) { item in
                            Button {
                                editingItem = item
                            } label: {
                                HistoryRow(item: item)
                            }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    deletingItem = item
                                }
                            }
                            .accessibilityHint("Opens this record for editing")
                        }
                    }
                }
            }
        }
        .navigationTitle("History")
        .sheet(item: $editingItem) { item in
            editor(for: item)
        }
        .confirmationDialog(
            "Delete this history item?",
            isPresented: showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let deletingItem {
                    delete(deletingItem)
                }
            }
            Button("Cancel", role: .cancel) {
                deletingItem = nil
            }
        } message: {
            Text("Only the selected record and its directly attached details will be removed.")
        }
        .alert("Unable to Make Change", isPresented: showingError) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The change could not be saved.")
        }
    }

    private var allItems: [HistoryItem] {
        var items = checkIns.map {
            HistoryItem(
                checkIn: $0,
                isMarkedForReport: reportMarker(
                    recordType: "dailyCheckIn",
                    recordID: $0.id
                ) != nil
            )
        }
        items += episodes.map {
            HistoryItem(
                episode: $0,
                symptomName: symptomName(for: $0),
                severity: $0.initialRating(in: changes)?.severity
            )
        }
        items += medications.map { HistoryItem(medication: $0) }
        items += dosePeriods.compactMap { period in
            medicationName(for: period.medicationID).map {
                HistoryItem(dosePeriod: period, medicationName: $0)
            }
        }
        items += medicationEvents.compactMap { event in
            medicationName(for: event.medicationID).map {
                HistoryItem(
                    medicationEvent: event,
                    medicationName: $0,
                    isMarkedForReport: reportMarker(
                        recordType: "medicationEvent",
                        recordID: event.id
                    ) != nil
                )
            }
        }
        items += journalEvents.map { HistoryItem(journalEvent: $0) }
        return items
    }

    private var visibleItems: [HistoryItem] {
        let calendar = Calendar.autoupdatingCurrent
        return allItems
            .filter { filter == .all || $0.category == filter }
            .filter { dateScope == .all || calendar.isDate($0.timestamp, inSameDayAs: selectedDate) }
            .sorted { $0.timestamp > $1.timestamp }
    }

    private var groupedItems: [(date: Date, items: [HistoryItem])] {
        let calendar = Calendar.autoupdatingCurrent
        let groups = Dictionary(grouping: visibleItems) {
            calendar.startOfDay(for: $0.timestamp)
        }
        return groups
            .map { (date: $0.key, items: $0.value) }
            .sorted { $0.date > $1.date }
    }

    private var emptyMessage: String {
        dateScope == .day
            ? "No matching records were saved for this date."
            : "Your saved journal records will appear here."
    }

    private var showingDeleteConfirmation: Binding<Bool> {
        Binding(
            get: { deletingItem != nil },
            set: { if !$0 { deletingItem = nil } }
        )
    }

    private var showingError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func moveSelectedDate(by days: Int) {
        guard let moved = Calendar.autoupdatingCurrent.date(
            byAdding: .day,
            value: days,
            to: selectedDate
        ) else { return }
        selectedDate = min(moved, .now)
    }

    private func symptomName(for episode: SymptomEpisode) -> String {
        symptoms.first { $0.id == episode.symptomDefinitionID }?.name ?? "Archived Symptom"
    }

    private func medicationName(for id: UUID) -> String? {
        medications.first { $0.id == id }?.name
    }

    @ViewBuilder
    private func editor(for item: HistoryItem) -> some View {
        switch item.record {
        case let .checkIn(checkIn):
            NavigationStack {
                DailyCheckInView(draft: dailyCheckInDraft, initialDate: checkIn.entryDate)
            }
        case let .episode(episode):
            let rating = episode.initialRating(in: changes)
            HistorySymptomEditor(
                episode: episode,
                initialChange: rating,
                symptomName: symptomName(for: episode),
                nextChange: changes.filter { $0.episodeID == episode.id && $0.id != rating?.id }
                    .map(\.timestamp).min()
            )
        case let .medication(medication):
            HistoryMedicationEditor(medication: medication)
        case let .dosePeriod(period):
            HistoryDosePeriodEditor(period: period, medicationName: item.title)
        case let .medicationEvent(event):
            HistoryMedicationEventEditor(
                event: event,
                medicationName: item.medicationName ?? "Medication",
                reportMarker: reportMarker(recordType: "medicationEvent", recordID: event.id)
            )
        case let .journalEvent(event):
            if AppointmentQuestion.matches(event.category) {
                AppointmentQuestionEditor(event: event)
            } else if ManualAssessmentKind.matches(event.category) {
                ManualAssessmentEditor(event: event)
            } else {
                JournalEventEditorView(event: event)
            }
        }
    }

    private func delete(_ item: HistoryItem) {
        switch item.record {
        case let .checkIn(checkIn):
            reportMarker(recordType: "dailyCheckIn", recordID: checkIn.id).map(modelContext.delete)
            observations
                .filter { $0.checkInID == checkIn.id }
                .forEach(modelContext.delete)
            modelContext.delete(checkIn)
        case let .episode(episode):
            changes
                .filter { $0.episodeID == episode.id }
                .forEach(modelContext.delete)
            modelContext.delete(episode)
        case let .medication(medication):
            dosePeriods
                .filter { $0.medicationID == medication.id }
                .forEach(modelContext.delete)
            medicationEvents
                .filter { $0.medicationID == medication.id }
                .forEach(modelContext.delete)
            modelContext.delete(medication)
        case let .dosePeriod(period):
            modelContext.delete(period)
        case let .medicationEvent(event):
            reportMarker(recordType: "medicationEvent", recordID: event.id).map(modelContext.delete)
            modelContext.delete(event)
        case let .journalEvent(event):
            if AppointmentQuestion.matches(event.category) {
                defer { deletingItem = nil }
                do { try AppointmentQuestion.delete(in: modelContext, eventID: event.id) }
                catch { errorMessage = "The question could not be deleted. Please try again." }
                return
            }
            if ManualAssessmentKind.matches(event.category) {
                defer { deletingItem = nil }
                do { try ManualAssessmentPersistence.delete(in: modelContext, eventID: event.id) }
                catch { errorMessage = "The assessment could not be deleted. Please try again." }
                return
            }
            JournalEventPersistence.delete(event, from: modelContext)
        }

        do {
            try modelContext.save()
            deletingItem = nil
        } catch {
            modelContext.rollback()
            deletingItem = nil
            errorMessage = "The selected record could not be deleted. Please try again."
        }
    }

    private func reportMarker(recordType: String, recordID: UUID) -> PatientReportMarker? {
        reportMarkers.first { $0.recordType == recordType && $0.recordID == recordID }
    }
}

private struct HistoryRow: View {
    let item: HistoryItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .foregroundStyle(.tint)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                if let detail = item.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(item.timestamp.formatted(date: .omitted, time: .shortened))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if item.isMarkedForReport {
                Image(systemName: "bookmark.fill")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Included in next report")
            }

            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        [item.title, item.detail, item.timestamp.formatted(date: .omitted, time: .shortened),
         item.isMarkedForReport ? "Included in next report" : nil]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

private struct HistoryItem: Identifiable {
    enum Record {
        case checkIn(DailyCheckIn)
        case episode(SymptomEpisode)
        case medication(Medication)
        case dosePeriod(MedicationDosePeriod)
        case medicationEvent(MedicationEvent)
        case journalEvent(JournalEvent)
    }

    let id: String
    let timestamp: Date
    let title: String
    let detail: String?
    let symbol: String
    let category: HistoryView.HistoryFilter
    let medicationName: String?
    let isMarkedForReport: Bool
    let record: Record

    init(checkIn: DailyCheckIn, isMarkedForReport: Bool = false) {
        id = "check-in-\(checkIn.id)"
        timestamp = checkIn.entryDate
        title = "Daily Check-In"
        detail = checkIn.notes
        symbol = "checkmark.circle"
        category = .checkIns
        medicationName = nil
        self.isMarkedForReport = isMarkedForReport
        record = .checkIn(checkIn)
    }

    init(episode: SymptomEpisode, symptomName: String, severity: Int?) {
        id = "episode-\(episode.id)"
        timestamp = episode.startDate
        title = symptomName
        let severityText = severity.map(historySeverityLabel) ?? "Severity Not Recorded"
        detail = severityText
        symbol = "waveform.path.ecg"
        category = .symptoms
        medicationName = nil
        isMarkedForReport = episode.patientMarkedForReport
        record = .episode(episode)
    }

    init(medication: Medication) {
        id = "medication-\(medication.id)"
        timestamp = medication.createdAt
        title = medication.name
        detail = medication.isActive ? "Medication Added · Active" : "Medication Added · Inactive"
        symbol = "pills.fill"
        category = .medications
        medicationName = medication.name
        isMarkedForReport = false
        record = .medication(medication)
    }

    init(dosePeriod: MedicationDosePeriod, medicationName: String) {
        id = "dose-\(dosePeriod.id)"
        timestamp = dosePeriod.startDate
        title = medicationName
        detail = [dosePeriod.doseText, dosePeriod.frequencyText]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        symbol = "pills"
        category = .medications
        self.medicationName = medicationName
        isMarkedForReport = false
        record = .dosePeriod(dosePeriod)
    }

    init(medicationEvent: MedicationEvent, medicationName: String, isMarkedForReport: Bool = false) {
        id = "medication-event-\(medicationEvent.id)"
        timestamp = medicationEvent.timestamp
        title = medicationName
        detail = historyMedicationEventLabel(medicationEvent.eventType)
        symbol = "cross.case"
        category = .medications
        self.medicationName = medicationName
        self.isMarkedForReport = isMarkedForReport
        record = .medicationEvent(medicationEvent)
    }

    init(journalEvent: JournalEvent) {
        id = "journal-event-\(journalEvent.id)"
        timestamp = journalEvent.timestamp
        if AppointmentQuestion.matches(journalEvent.category) {
            title = "Appointment Question"
            symbol = "questionmark.bubble"
            category = .questions
        } else if let assessment = ManualAssessmentKind(rawValue: journalEvent.category) {
            title = assessment.label + " assessment"
            symbol = "figure.walk"
            category = .assessments
        } else {
            title = JournalEventCategory.label(for: journalEvent.category)
            symbol = "calendar.badge.exclamationmark"
            category = .events
        }
        detail = journalEvent.notes
        medicationName = nil
        isMarkedForReport = journalEvent.patientMarkedForReport
        record = .journalEvent(journalEvent)
    }
}

private struct HistorySymptomEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let episode: SymptomEpisode
    let initialChange: SymptomChange?
    let symptomName: String
    let nextChange: Date?
    let latestTimestamp: Date

    @State private var startDate: Date
    @State private var severity: Int
    @State private var notes: String
    @State private var patientMarkedForReport: Bool
    @State private var errorMessage: String?

    init(episode: SymptomEpisode, initialChange: SymptomChange?, symptomName: String, nextChange: Date?) {
        self.episode = episode
        self.initialChange = initialChange
        self.symptomName = symptomName
        // Keep legacy updates and recorded end dates in chronological order.
        self.nextChange = nextChange
        latestTimestamp = min(.now, episode.endDate ?? .distantFuture, nextChange ?? .distantFuture)
        _startDate = State(initialValue: episode.startDate)
        _severity = State(initialValue: initialChange?.severity ?? 1)
        _notes = State(initialValue: episode.notes ?? "")
        _patientMarkedForReport = State(initialValue: episode.patientMarkedForReport)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Symptom") {
                    Text(symptomName)
                    Picker("Severity", selection: $severity) {
                        Text("Mild").tag(1)
                        Text("Moderate").tag(2)
                        Text("Severe").tag(3)
                    }
                }

                Section("Date and Time") {
                    DatePicker("Recorded", selection: $startDate, in: ...latestTimestamp)
                }

                Section("Note") {
                    TextField("Optional note", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                    Toggle("Include in Next Report", isOn: $patientMarkedForReport)
                        .disabled(notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Edit Symptom")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { editorToolbar(save: save, dismiss: dismiss) }
            .historySaveError($errorMessage)
        }
    }

    private func save() {
        if startDate != episode.startDate, let nextChange, startDate >= nextChange {
            errorMessage = "Choose a time before the first saved update for this entry."
            return
        }
        episode.startDate = startDate
        episode.notes = notes.isEmpty ? nil : notes
        episode.patientMarkedForReport = !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && patientMarkedForReport
        episode.modifiedAt = .now
        if let initialChange {
            initialChange.timestamp = startDate
            initialChange.severity = severity
        } else {
            modelContext.insert(
                SymptomChange(
                    episodeID: episode.id,
                    timestamp: startDate,
                    severity: severity
                )
            )
        }
        saveAndDismiss(modelContext, dismiss: dismiss, errorMessage: $errorMessage)
    }
}

private struct HistoryMedicationEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let medication: Medication

    @State private var name: String
    @State private var notes: String
    @State private var isActive: Bool
    @State private var errorMessage: String?

    init(medication: Medication) {
        self.medication = medication
        _name = State(initialValue: medication.name)
        _notes = State(initialValue: medication.notes ?? "")
        _isActive = State(initialValue: medication.isActive)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Medication name", text: $name)
                TextField("Optional notes", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
                Toggle("Active", isOn: $isActive)
            }
            .navigationTitle("Edit Medication")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                editorToolbar(
                    save: save,
                    dismiss: dismiss,
                    saveDisabled: trimmedName.isEmpty
                )
            }
            .historySaveError($errorMessage)
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        medication.name = trimmedName
        medication.notes = notes.isEmpty ? nil : notes
        medication.isActive = isActive
        medication.modifiedAt = .now
        saveAndDismiss(modelContext, dismiss: dismiss, errorMessage: $errorMessage)
    }
}

private struct HistoryDosePeriodEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var allDosePeriods: [MedicationDosePeriod]
    let period: MedicationDosePeriod
    let medicationName: String

    @State private var doseText: String
    @State private var frequencyText: String
    @State private var startDate: Date
    @State private var hasEndDate: Bool
    @State private var endDate: Date
    @State private var errorMessage: String?

    init(period: MedicationDosePeriod, medicationName: String) {
        self.period = period
        self.medicationName = medicationName
        _doseText = State(initialValue: period.doseText)
        _frequencyText = State(initialValue: period.frequencyText)
        _startDate = State(initialValue: period.startDate)
        _hasEndDate = State(initialValue: period.endDate != nil)
        _endDate = State(initialValue: max(period.startDate, period.endDate ?? .now))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Medication") { Text(medicationName) }
                Section("Dose") {
                    TextField("Dose", text: $doseText)
                    TextField("Frequency", text: $frequencyText)
                }
                Section("Dates") {
                    DatePicker("Started", selection: $startDate, displayedComponents: .date)
                    Toggle("Has End Date", isOn: $hasEndDate)
                    if hasEndDate {
                        DatePicker("Ended", selection: $endDate, in: startDate..., displayedComponents: .date)
                    }
                }
            }
            .navigationTitle("Edit Dose Period")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { editorToolbar(save: save, dismiss: dismiss, saveDisabled: trimmedDose.isEmpty) }
            .onChange(of: startDate) { if endDate < startDate { endDate = startDate } }
            .historySaveError($errorMessage)
        }
    }

    private var trimmedDose: String { doseText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        let proposedEnd = hasEndDate ? endDate : nil
        guard !DataIntegrityRules.hasOverlappingDosePeriod(
            medicationID: period.medicationID,
            start: startDate,
            end: proposedEnd,
            excludingID: period.id,
            periods: allDosePeriods
        ) else {
            errorMessage = "These dates overlap another dose period for this medication. Adjust the dates before saving."
            return
        }
        period.doseText = trimmedDose
        period.frequencyText = frequencyText.trimmingCharacters(in: .whitespacesAndNewlines)
        period.startDate = startDate
        period.endDate = proposedEnd
        period.modifiedAt = .now
        saveAndDismiss(modelContext, dismiss: dismiss, errorMessage: $errorMessage)
    }
}

private struct HistoryMedicationEventEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let event: MedicationEvent
    let medicationName: String
    let reportMarker: PatientReportMarker?

    @State private var eventType: String
    @State private var timestamp: Date
    @State private var notes: String
    @State private var patientMarkedForReport: Bool
    @State private var errorMessage: String?

    init(event: MedicationEvent, medicationName: String, reportMarker: PatientReportMarker?) {
        self.event = event
        self.medicationName = medicationName
        self.reportMarker = reportMarker
        _eventType = State(initialValue: event.eventType)
        _timestamp = State(initialValue: event.timestamp)
        _notes = State(initialValue: event.notes ?? "")
        _patientMarkedForReport = State(initialValue: reportMarker != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Medication") { Text(medicationName) }
                Picker("Event", selection: $eventType) {
                    ForEach(historyMedicationEventTypes, id: \.value) { type in
                        Text(type.label).tag(type.value)
                    }
                }
                DatePicker("Date and Time", selection: $timestamp, in: ...Date.now)
                TextField("Optional note", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
                Toggle("Include in Next Report", isOn: $patientMarkedForReport)
            }
            .navigationTitle("Edit Medication Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { editorToolbar(save: save, dismiss: dismiss) }
            .historySaveError($errorMessage)
        }
    }

    private func save() {
        event.eventType = eventType
        event.timestamp = timestamp
        event.notes = notes.isEmpty ? nil : notes
        if patientMarkedForReport && reportMarker == nil {
            modelContext.insert(PatientReportMarker(recordType: "medicationEvent", recordID: event.id))
        } else if !patientMarkedForReport, let reportMarker {
            modelContext.delete(reportMarker)
        }
        saveAndDismiss(modelContext, dismiss: dismiss, errorMessage: $errorMessage)
    }
}

private let historyMedicationEventTypes = [
    (value: "missedDose", label: "Missed Dose"),
    (value: "lateDose", label: "Dose Taken Late"),
    (value: "prnDose", label: "PRN / As-Needed Dose"),
    (value: "medicationStarted", label: "Medication Started"),
    (value: "medicationStopped", label: "Medication Stopped"),
    (value: "doseChanged", label: "Dose Changed"),
    (value: "suspectedSideEffect", label: "Suspected Side Effect")
]

private func historyMedicationEventLabel(_ value: String) -> String {
    historyMedicationEventTypes.first { $0.value == value }?.label ?? "Medication Event"
}

private func historySeverityLabel(_ value: Int) -> String {
    switch value {
    case 1: "Mild"
    case 2: "Moderate"
    case 3: "Severe"
    default: "Severity Not Recorded"
    }
}

@ToolbarContentBuilder
private func editorToolbar(
    save: @escaping () -> Void,
    dismiss: DismissAction,
    saveDisabled: Bool = false
) -> some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
        Button("Cancel") { dismiss() }
    }
    ToolbarItem(placement: .confirmationAction) {
        Button("Save", action: save)
            .disabled(saveDisabled)
    }
}

private func saveAndDismiss(
    _ modelContext: ModelContext,
    dismiss: DismissAction,
    errorMessage: Binding<String?>
) {
    do {
        try modelContext.save()
        dismiss()
    } catch {
        modelContext.rollback()
        errorMessage.wrappedValue = "The record could not be saved. Please try again."
    }
}

private extension View {
    func historySaveError(_ errorMessage: Binding<String?>) -> some View {
        alert(
            "Unable to Save",
            isPresented: Binding(
                get: { errorMessage.wrappedValue != nil },
                set: { if !$0 { errorMessage.wrappedValue = nil } }
            )
        ) {
            Button("OK") { errorMessage.wrappedValue = nil }
        } message: {
            Text(errorMessage.wrappedValue ?? "The record could not be saved.")
        }
    }
}
