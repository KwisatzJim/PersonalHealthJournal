import SwiftData
import SwiftUI

@MainActor
enum AppointmentQuestion {
    nonisolated static let category = "Appointment Question"

    nonisolated static func matches(_ category: String) -> Bool {
        category == Self.category
    }

    enum ValidationError: LocalizedError {
        case emptyQuestion
        case missingQuestion

        var errorDescription: String? {
            switch self {
            case .emptyQuestion: "Enter a question."
            case .missingQuestion: "This question is no longer available."
            }
        }
    }

    @discardableResult
    static func save(
        in context: ModelContext, eventID: UUID? = nil, text: String, now: Date = .now
    ) throws -> UUID {
        let questionText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !questionText.isEmpty else { throw ValidationError.emptyQuestion }

        return try commit(in: context) { context in
            if let eventID {
                let event = try question(with: eventID, in: context)
                event.notes = questionText
                event.impact = nil
                event.patientMarkedForReport = false
                event.modifiedAt = now
                return eventID
            }

            let event = JournalEvent(timestamp: now, category: category, notes: questionText)
            event.createdAt = now
            event.modifiedAt = now
            context.insert(event)
            return event.id
        }
    }

    static func delete(in context: ModelContext, eventID: UUID) throws {
        try commit(in: context) { context in
            context.delete(try question(with: eventID, in: context))
        }
    }

    private static func question(with id: UUID, in context: ModelContext) throws -> JournalEvent {
        var descriptor = FetchDescriptor(predicate: #Predicate<JournalEvent> { $0.id == id })
        descriptor.fetchLimit = 1
        guard let event = try context.fetch(descriptor).first, matches(event.category) else {
            throw ValidationError.missingQuestion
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

struct AppointmentQuestionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    private let eventID: UUID?
    @State private var text: String
    @State private var confirmingDelete = false
    @State private var errorMessage: String?
    @FocusState private var questionIsFocused: Bool

    init(event: JournalEvent? = nil) {
        eventID = event?.id
        _text = State(initialValue: event?.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Question for Your Appointment") {
                    TextField("What would you like to ask?", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($questionIsFocused)
                }

                if eventID != nil {
                    Section {
                        Button("Delete Question", systemImage: "trash", role: .destructive) {
                            confirmingDelete = true
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(eventID == nil ? "Add Question" : "Edit Question")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { questionIsFocused = false }
                }
            }
            .confirmationDialog("Delete Question?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the saved question from your journal.")
            }
            .alert(
                "Unable to Update Question",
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
            try AppointmentQuestion.save(in: modelContext, eventID: eventID, text: text)
            dismiss()
        } catch let error as AppointmentQuestion.ValidationError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = "The question could not be saved. Please try again."
        }
    }

    private func delete() {
        guard let eventID else { return }
        do {
            try AppointmentQuestion.delete(in: modelContext, eventID: eventID)
            dismiss()
        } catch let error as AppointmentQuestion.ValidationError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = "The question could not be removed. Please try again."
        }
    }
}
