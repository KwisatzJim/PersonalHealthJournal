import SwiftData
import SwiftUI

struct LocalDataDeletionResult: Equatable {
    let deletedPersonalRecordCount: Int
    let restoredBuiltInSymptomCount: Int
}

enum LocalDataDeletionError: LocalizedError {
    case verificationFailed

    var errorDescription: String? {
        "The deletion could not be verified. The app attempted to restore the original database."
    }
}

@MainActor
enum LocalDataDeletionService {
    static func deleteAllAppData(
        from context: ModelContext, exportStore: TemporaryShareExportStore = TemporaryShareExportStore()
    ) throws -> LocalDataDeletionResult {
        let recoverySnapshot = try BackupService.capture(from: context)
        let personalCount = recoverySnapshot.checkIns.count
            + recoverySnapshot.symptomDefinitions.filter { !$0.isBuiltIn }.count
            + recoverySnapshot.observations.count
            + recoverySnapshot.episodes.count
            + recoverySnapshot.changes.count
            + recoverySnapshot.medications.count
            + recoverySnapshot.dosePeriods.count
            + recoverySnapshot.medicationEvents.count
            + recoverySnapshot.journalEvents.count
            + recoverySnapshot.reportMarkers.count

        // The confirmed action includes app-owned temporary exports. A cleanup
        // failure leaves the database intact and goes through the existing error alert.
        try exportStore.purge()

        do {
            try context.fetch(FetchDescriptor<PatientReportMarker>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<SymptomChange>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<DailySymptomObservation>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<SymptomEpisode>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<MedicationEvent>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<MedicationDosePeriod>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<JournalEvent>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<DailyCheckIn>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<SymptomDefinition>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<Medication>()).forEach(context.delete)

            try SymptomCatalogSeeder.seedIfNeeded(in: context)

            let builtIns = try context.fetch(FetchDescriptor<SymptomDefinition>())
            guard try context.fetchCount(FetchDescriptor<DailyCheckIn>()) == 0,
                  try context.fetchCount(FetchDescriptor<DailySymptomObservation>()) == 0,
                  try context.fetchCount(FetchDescriptor<SymptomEpisode>()) == 0,
                  try context.fetchCount(FetchDescriptor<SymptomChange>()) == 0,
                  try context.fetchCount(FetchDescriptor<Medication>()) == 0,
                  try context.fetchCount(FetchDescriptor<MedicationDosePeriod>()) == 0,
                  try context.fetchCount(FetchDescriptor<MedicationEvent>()) == 0,
                  try context.fetchCount(FetchDescriptor<JournalEvent>()) == 0,
                  try context.fetchCount(FetchDescriptor<PatientReportMarker>()) == 0,
                  !builtIns.isEmpty,
                  builtIns.allSatisfy(\.isBuiltIn) else {
                throw LocalDataDeletionError.verificationFailed
            }

            return LocalDataDeletionResult(
                deletedPersonalRecordCount: personalCount,
                restoredBuiltInSymptomCount: builtIns.count
            )
        } catch {
            context.rollback()
            try? BackupService.restore(recoverySnapshot, into: context)
            throw error
        }
    }
}

struct DeleteAllDataView: View {
    static let confirmationPhrase = "DELETE ALL APP DATA"

    @Environment(\.modelContext) private var modelContext
    @State private var typedConfirmation = ""
    @State private var showingFinalConfirmation = false
    @State private var isDeleting = false
    @State private var resultMessage: String?
    @State private var errorMessage: String?
    @FocusState private var confirmationIsFocused: Bool

    var body: some View {
        List {
            Section {
                Label("This permanently removes journal records, custom symptoms, medications, events, report markers, and the app’s temporary ZIP and PDF exports.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } header: {
                Text("Permanent Deletion")
            }

            Section("Apple Health") {
                Text("This does not automatically delete data previously written to Apple Health.")
                    .font(.headline)
            }

            Section("Files Outside the App") {
                Text("Encrypted backups, portable exports, and iCloud Drive backup files are not deleted. They can still be used to restore data and must be removed separately if you no longer want them.")
            }

            Section {
                Text("Type \(Self.confirmationPhrase) to continue.")
                TextField(Self.confirmationPhrase, text: $typedConfirmation)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($confirmationIsFocused)

                Button("Delete All App Data", role: .destructive) {
                    showingFinalConfirmation = true
                }
                .disabled(typedConfirmation != Self.confirmationPhrase || isDeleting)
            } header: {
                Text("Confirmation")
            } footer: {
                Text("The built-in symptom choices will be recreated so the empty app remains usable.")
            }

            if let resultMessage {
                Section("Completed") {
                    Label(resultMessage, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
        }
        .navigationTitle("Delete All App Data")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { confirmationIsFocused = false }
            }
        }
        .confirmationDialog(
            "Permanently delete the application database?",
            isPresented: $showingFinalConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete All App Data", role: .destructive) { deleteData() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone inside the app. Apple Health and external backup files will not be changed.")
        }
        .alert("Deletion Failed", isPresented: showingError) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "The database was not deleted.")
        }
    }

    private var showingError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func deleteData() {
        guard typedConfirmation == Self.confirmationPhrase else { return }
        isDeleting = true
        do {
            let result = try LocalDataDeletionService.deleteAllAppData(from: modelContext)
            resultMessage = "Deleted and verified \(result.deletedPersonalRecordCount) personal record\(result.deletedPersonalRecordCount == 1 ? "" : "s")."
            typedConfirmation = ""
        } catch {
            errorMessage = error.localizedDescription
        }
        isDeleting = false
    }
}
