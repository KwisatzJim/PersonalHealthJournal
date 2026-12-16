import SwiftData
import SwiftUI

enum ManualAssessmentKind: String, CaseIterable, Identifiable {
    case balance = "Assessment: Balance"
    case strength = "Assessment: Strength"
    case flexibility = "Assessment: Flexibility"
    case movementMechanics = "Assessment: Movement Mechanics"
    case other = "Assessment: Other"

    var id: Self { self }

    var label: String {
        switch self {
        case .balance: "Balance"
        case .strength: "Strength"
        case .flexibility: "Flexibility"
        case .movementMechanics: "Movement Mechanics"
        case .other: "Other"
        }
    }

    static func matches(_ category: String) -> Bool {
        Self(rawValue: category) != nil
    }
}

@MainActor
enum ManualAssessmentPersistence {
    enum ValidationError: LocalizedError {
        case emptyResult
        case futureDate
        case missingAssessment

        var errorDescription: String? {
            switch self {
            case .emptyResult: "Enter an assessment result."
            case .futureDate: "Choose a date and time that has already occurred."
            case .missingAssessment: "This assessment is no longer available."
            }
        }
    }

    @discardableResult
    static func save(
        in context: ModelContext, eventID: UUID? = nil, kind: ManualAssessmentKind,
        timestamp: Date, result: String, now: Date = .now
    ) throws -> UUID {
        let result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw ValidationError.emptyResult }
        guard timestamp <= now else { throw ValidationError.futureDate }

        return try commit(in: context) { context in
            if let eventID {
                let event = try assessment(with: eventID, in: context)
                event.category = kind.rawValue
                event.timestamp = timestamp
                event.notes = result
                event.impact = nil
                event.patientMarkedForReport = false
                event.modifiedAt = now
                return eventID
            }

            let event = JournalEvent(timestamp: timestamp, category: kind.rawValue, notes: result)
            event.createdAt = now
            event.modifiedAt = now
            context.insert(event)
            return event.id
        }
    }

    static func delete(in context: ModelContext, eventID: UUID) throws {
        try commit(in: context) { context in
            context.delete(try assessment(with: eventID, in: context))
        }
    }

    private static func assessment(with id: UUID, in context: ModelContext) throws -> JournalEvent {
        let predicate = #Predicate<JournalEvent> { $0.id == id }
        var descriptor = FetchDescriptor(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let event = try context.fetch(descriptor).first, ManualAssessmentKind.matches(event.category) else {
            throw ValidationError.missingAssessment
        }
        return event
    }

    private static func commit<Result>(
        in context: ModelContext, change: (ModelContext) throws -> Result
    ) throws -> Result {
        // Keep unrelated pending changes out of this save and any rollback.
        let transactionContext = context.hasChanges ? ModelContext(context.container) : context
        do {
            let result = try change(transactionContext)
            try transactionContext.save()
            return result
        } catch {
            transactionContext.rollback()
            throw error
        }
    }
}

struct ManualAssessmentsView: View {
    private struct EditorPresentation: Identifiable {
        let id = UUID()
        let event: JournalEvent?
    }

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \JournalEvent.timestamp, order: .reverse) private var events: [JournalEvent]
    @State private var editor: EditorPresentation?
    @State private var pendingDelete: JournalEvent?
    @State private var showingDelete = false
    @State private var deleteError: String?

    var body: some View {
        List {
            Section {
                Button("Record an Assessment", systemImage: "plus.circle") {
                    editor = EditorPresentation(event: nil)
                }
            } footer: {
                Text("Record a result from an assessment you already completed. Include its units when useful.")
            }

            Section("Saved Assessments") {
                let assessments = events.filter { ManualAssessmentKind.matches($0.category) }
                if assessments.isEmpty {
                    Text("No assessments recorded.").foregroundStyle(.secondary)
                }
                ForEach(assessments) { event in
                    Button {
                        editor = EditorPresentation(event: event)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ManualAssessmentKind(rawValue: event.category)?.label ?? "Assessment")
                                .font(.headline)
                            Text(event.timestamp, format: .dateTime.month().day().year().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let result = event.notes {
                                Text(result).font(.subheadline)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit this assessment")
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            pendingDelete = event
                            showingDelete = true
                        }
                    }
                }
            }
        }
        .navigationTitle("Manual Assessments")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editor) { ManualAssessmentEditor(event: $0.event) }
        .confirmationDialog(
            "Delete Assessment?", isPresented: $showingDelete, titleVisibility: .visible,
            presenting: pendingDelete
        ) { event in
            Button("Delete", role: .destructive) { delete(event.id) }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("This removes the assessment from your journal.")
        }
        .alert(
            "Unable to Delete Assessment",
            isPresented: Binding(
                get: { deleteError != nil },
                set: { if !$0 { deleteError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "Please try again.")
        }
    }

    private func delete(_ id: UUID) {
        defer { pendingDelete = nil }
        do {
            try ManualAssessmentPersistence.delete(in: modelContext, eventID: id)
        } catch let error as ManualAssessmentPersistence.ValidationError {
            deleteError = error.localizedDescription
        } catch {
            deleteError = "The assessment could not be removed. Please try again."
        }
    }
}

struct ManualAssessmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @FocusState private var resultIsFocused: Bool

    private let eventID: UUID?
    @State private var kind: ManualAssessmentKind
    @State private var timestamp: Date
    @State private var result: String
    @State private var errorMessage: String?

    init(event: JournalEvent? = nil) {
        eventID = event?.id
        _kind = State(initialValue: event.flatMap { ManualAssessmentKind(rawValue: $0.category) } ?? .balance)
        _timestamp = State(initialValue: event?.timestamp ?? .now)
        _result = State(initialValue: event?.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Assessment Type", selection: $kind) {
                        ForEach(ManualAssessmentKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    DatePicker(
                        "Date and Time", selection: $timestamp, in: ...Date.now,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }
                Section {
                    TextField("Result", text: $result, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($resultIsFocused)
                } footer: {
                    Text("Include the test name, value and units when applicable.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(eventID == nil ? "Record Assessment" : "Edit Assessment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { resultIsFocused = false }
                }
            }
            .alert(
                "Unable to Save Assessment",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
        }
    }

    private func save() {
        do {
            try ManualAssessmentPersistence.save(
                in: modelContext, eventID: eventID, kind: kind, timestamp: timestamp, result: result
            )
            dismiss()
        } catch let error as ManualAssessmentPersistence.ValidationError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = "The assessment could not be saved. Please try again."
        }
    }
}
