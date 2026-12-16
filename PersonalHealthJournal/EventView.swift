import SwiftData
import SwiftUI

enum JournalEventCategory: String, CaseIterable, Identifiable {
    static let originalHistoricalNote = "Historical Note (Original)"

    // These records share storage with journal events, but have their own
    // editors and disclosure rules. Never treat them as ordinary notes.
    static func isDedicatedRecord(_ category: String) -> Bool {
        ManualAssessmentKind.matches(category) || AppointmentQuestion.matches(category)
    }

    static func isLifeEvent(_ category: String) -> Bool {
        category != originalHistoricalNote && !isDedicatedRecord(category)
    }

    case stressfulEvent
    case illness
    case injuryOrFall
    case unusualPhysicalActivity
    case unusualMentalEffort
    case poorSleep
    case work
    case family
    case relationship
    case medical
    case financial
    case lossOrGrief
    case positiveEvent
    case other

    var id: Self { self }

    var label: String {
        switch self {
        case .stressfulEvent: "Stressful Event"
        case .illness: "Illness"
        case .injuryOrFall: "Injury / Fall"
        case .unusualPhysicalActivity: "Unusual Physical Activity"
        case .unusualMentalEffort: "Unusual Mental Effort"
        case .poorSleep: "Poor Sleep"
        case .work: "Work"
        case .family: "Family"
        case .relationship: "Relationship"
        case .medical: "Medical"
        case .financial: "Financial"
        case .lossOrGrief: "Loss / Grief"
        case .positiveEvent: "Positive Event"
        case .other: "Other"
        }
    }

    static func label(for rawValue: String) -> String {
        Self(rawValue: rawValue)?.label ?? "Other"
    }
}

@MainActor
enum JournalEventPersistence {
    @discardableResult
    static func create(
        in context: ModelContext,
        timestamp: Date,
        category: JournalEventCategory,
        impact: Int? = nil,
        notes: String? = nil,
        patientMarkedForReport: Bool = false
    ) -> JournalEvent {
        let event = JournalEvent(
            timestamp: timestamp,
            category: category.rawValue,
            impact: impact,
            notes: normalizedNotes(notes),
            patientMarkedForReport: patientMarkedForReport
        )
        context.insert(event)
        return event
    }

    static func update(
        _ event: JournalEvent,
        timestamp: Date,
        category: JournalEventCategory,
        impact: Int?,
        notes: String?,
        patientMarkedForReport: Bool,
        modifiedAt: Date = .now
    ) {
        guard !JournalEventCategory.isDedicatedRecord(event.category) else { return }
        event.timestamp = timestamp
        if event.category != JournalEventCategory.originalHistoricalNote {
            event.category = category.rawValue
        }
        event.impact = impact
        event.notes = normalizedNotes(notes)
        event.patientMarkedForReport = patientMarkedForReport
        event.modifiedAt = modifiedAt
    }

    static func delete(_ event: JournalEvent, from context: ModelContext) {
        context.delete(event)
    }

    private static func normalizedNotes(_ notes: String?) -> String? {
        guard let notes, !notes.isEmpty else { return nil }
        return notes
    }
}

struct LogEventView: View {
    private struct QuickAction: Identifiable {
        let category: JournalEventCategory
        let label: String
        let symbol: String
        let impact: Int?

        var id: JournalEventCategory { category }
    }

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \JournalEvent.timestamp, order: .reverse) private var records: [JournalEvent]
    private var events: [JournalEvent] { records.filter { !JournalEventCategory.isDedicatedRecord($0.category) } }

    @State private var showingNewEvent = false
    @State private var confirmationMessage: String?
    @State private var saveError: String?

    private let quickActions = [
        QuickAction(category: .poorSleep, label: "Poor Sleep", symbol: "bed.double", impact: nil),
        QuickAction(category: .stressfulEvent, label: "High Stress", symbol: "bolt.heart", impact: 3),
        QuickAction(
            category: .unusualPhysicalActivity,
            label: "Very Active",
            symbol: "figure.walk",
            impact: 3
        )
    ]

    var body: some View {
        List {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120))], spacing: 12) {
                    ForEach(quickActions) { action in
                        Button {
                            quickLog(action)
                        } label: {
                            Label(action.label, systemImage: action.symbol)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Quick Log")
            } footer: {
                Text("Quick actions record the current date and time immediately.")
            }

            Section {
                Button("Create Detailed Event", systemImage: "plus.circle") {
                    showingNewEvent = true
                }
                NavigationLink("Manual Assessments") { ManualAssessmentsView() }
            }

            Section("Saved Events") {
                if events.isEmpty {
                    Text("No events recorded.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(events) { event in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(JournalEventCategory.label(for: event.category))
                                if event.patientMarkedForReport {
                                    Image(systemName: "bookmark.fill")
                                        .foregroundStyle(.tint)
                                        .accessibilityLabel("Marked for report")
                                }
                            }

                            Text(event.timestamp.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            if let impact = event.impact {
                                Text("Impact / Severity: \(impactLabel(impact))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            if let notes = event.notes {
                                Text(notes)
                                    .font(.subheadline)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Log Event")
        .sheet(isPresented: $showingNewEvent) {
            JournalEventEditorView()
        }
        .alert("Event Saved", isPresented: showConfirmation) {
            Button("OK") { confirmationMessage = nil }
        } message: {
            Text(confirmationMessage ?? "The event was saved.")
        }
        .alert("Unable to Save", isPresented: showError) {
            Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "The event could not be saved.")
        }
    }

    private var showConfirmation: Binding<Bool> {
        Binding(
            get: { confirmationMessage != nil },
            set: { if !$0 { confirmationMessage = nil } }
        )
    }

    private var showError: Binding<Bool> {
        Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )
    }

    private func quickLog(_ action: QuickAction) {
        JournalEventPersistence.create(
            in: modelContext,
            timestamp: .now,
            category: action.category,
            impact: action.impact
        )

        do {
            try modelContext.save()
            confirmationMessage = "\(action.label) was recorded with the current time."
        } catch {
            modelContext.rollback()
            saveError = "The quick event could not be saved. Please try again."
        }
    }
}

struct JournalEventEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let event: JournalEvent?

    @State private var category: JournalEventCategory
    @State private var timestamp: Date
    @State private var impact: Int?
    @State private var notes: String
    @State private var patientMarkedForReport: Bool
    @State private var errorMessage: String?
    @FocusState private var notesAreFocused: Bool

    init(event: JournalEvent? = nil, initialDate: Date? = nil) {
        self.event = event
        _category = State(initialValue: JournalEventCategory(rawValue: event?.category ?? "") ?? .stressfulEvent)
        _timestamp = State(initialValue: event?.timestamp ?? initialDate ?? .now)
        _impact = State(initialValue: event?.impact)
        _notes = State(initialValue: event?.notes ?? "")
        _patientMarkedForReport = State(initialValue: event?.patientMarkedForReport ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                if event?.category == JournalEventCategory.originalHistoricalNote {
                    LabeledContent("Category", value: JournalEventCategory.originalHistoricalNote)
                } else {
                    Picker("Category", selection: $category) {
                        ForEach(JournalEventCategory.allCases) { category in
                            Text(category.label).tag(category)
                        }
                    }
                }

                DatePicker(
                    "Date and Time",
                    selection: $timestamp,
                    in: ...Date.now,
                    displayedComponents: [.date, .hourAndMinute]
                )

                Picker("Impact / Severity", selection: $impact) {
                    Text("Not Recorded").tag(Int?.none)
                    Text("Low / Mild").tag(Int?.some(1))
                    Text("Moderate").tag(Int?.some(2))
                    Text("High / Severe").tag(Int?.some(3))
                }

                TextField("Optional note", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
                    .textInputAutocapitalization(.sentences)
                    .focused($notesAreFocused)

                Toggle("Include in Next Report", isOn: $patientMarkedForReport)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(event == nil ? "New Event" : "Edit Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { notesAreFocused = false }
                }
            }
            .alert("Unable to Save", isPresented: showError) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "The event could not be saved.")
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
        if let event {
            JournalEventPersistence.update(
                event,
                timestamp: timestamp,
                category: category,
                impact: impact,
                notes: notes,
                patientMarkedForReport: patientMarkedForReport
            )
        } else {
            JournalEventPersistence.create(
                in: modelContext,
                timestamp: timestamp,
                category: category,
                impact: impact,
                notes: notes,
                patientMarkedForReport: patientMarkedForReport
            )
        }

        do {
            try modelContext.save()
            dismiss()
        } catch {
            modelContext.rollback()
            errorMessage = "The event could not be saved. Please try again."
        }
    }
}

func impactLabel(_ impact: Int) -> String {
    switch impact {
    case 1: "Low / Mild"
    case 2: "Moderate"
    case 3: "High / Severe"
    default: "Not Recorded"
    }
}
