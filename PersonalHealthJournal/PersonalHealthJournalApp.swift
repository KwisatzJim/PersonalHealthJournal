import SwiftUI
import SwiftData
import UIKit

@main
struct PersonalHealthJournalApp: App {
    @UIApplicationDelegateAdaptor(ExportCleanupDelegate.self) private var exportCleanup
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


@MainActor
final class ExportCleanupDelegate: NSObject, UIApplicationDelegate {
    private var awaitingStartupCleanup = true

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        cleanAbandonedExports(whenAvailable: application)
        return true
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        cleanAbandonedExports(whenAvailable: application)
    }

    private func cleanAbandonedExports(whenAvailable application: UIApplication) {
        guard awaitingStartupCleanup, application.isProtectedDataAvailable else { return }
        do {
            try TemporaryShareExportStore().purge(preservingCurrentLaunch: true)
            awaitingStartupCleanup = false
        } catch {
            // Try again when protected data becomes available. The sweep always
            // skips this launch's shares, including any created before that retry.
        }
    }
}
