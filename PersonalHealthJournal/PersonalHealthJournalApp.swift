import SwiftUI
import SwiftData

@main
struct PersonalHealthJournalApp: App {
    private let modelContainer: ModelContainer
    @StateObject private var appLock: AppLockController

    init() {
        _appLock = StateObject(wrappedValue: AppLockController(
            initiallyLocked: UserDefaults.standard.bool(forKey: "requireFaceIDToOpenApp")
        ))
        do {
            let container = try ModelContainer(
                for: HealthJournalSchemaV1.DailyCheckIn.self,
                SymptomDefinition.self,
                DailySymptomObservation.self,
                SymptomEpisode.self,
                SymptomChange.self,
                Medication.self,
                MedicationDosePeriod.self,
                MedicationEvent.self,
                JournalEvent.self,
                PatientReportMarker.self,
                migrationPlan: HealthJournalMigrationPlan.self
            )
            try SymptomCatalogSeeder.seedIfNeeded(in: container.mainContext)
            modelContainer = container
        } catch {
            fatalError("Unable to initialize the local database.")
        }
    }

    var body: some Scene {
        WindowGroup {
            AppPrivacyGate(controller: appLock) {
                ContentView()
                    .environmentObject(appLock)
            }
        }
        .modelContainer(modelContainer)
    }
}
