import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct PortableExportView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var sharedExport: TemporaryShareExport?
    @State private var pendingImport: HealthJournalBackup?
    @State private var isChoosingImport = false
    @State private var showImportConfirmation = false
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                LabeledContent("CSV", value: "10 category files")
                LabeledContent("JSON", value: "Complete structured export")
                LabeledContent("Documentation", value: "README included")
            } footer: {
                Text("Only records owned by Personal Health Journal are exported. Apple Health measurements and its raw database are not included.")
            }

            Section {
                Button {
                    exportAllData()
                } label: {
                    Label("Export All Data", systemImage: "shippingbox.and.arrow.backward")
                }
                .disabled(isWorking)

                Button {
                    isChoosingImport = true
                } label: {
                    Label("Restore Portable Export", systemImage: "arrow.counterclockwise")
                }
                .disabled(isWorking)
            } footer: {
                Text("The ZIP file is not encrypted and may contain sensitive health notes. Restore validates every record and relationship before asking permission to replace current data.")
            }

            if isWorking {
                Section { ProgressView("Creating portable export…") }
            }
            if let statusMessage {
                Section("Status") { Text(statusMessage).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Portable Export")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sharedExport) { export in
            TemporaryShareActivityView(export: export)
        }
        .fileImporter(
            isPresented: $isChoosingImport,
            allowedContentTypes: [.zip],
            allowsMultipleSelection: false,
            onCompletion: selectPortableExport
        )
        .alert("Restore This Portable Export?", isPresented: $showImportConfirmation) {
            Button("Cancel", role: .cancel) { pendingImport = nil }
            Button("Replace Current Data", role: .destructive) { restorePortableExport() }
        } message: {
            if let metadata = pendingImport?.metadata {
                Text("Validated export containing \(metadata.recordCount) app-owned records. Current app data will be replaced.")
            }
        }
        .alert("Export Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "The portable export could not be created.")
        }
    }

    private func exportAllData() {
        isWorking = true
        do {
            let snapshot = try BackupService.capture(from: modelContext)
            let export = try PortableExportService.createArchive(from: snapshot)
            statusMessage = "Portable export created: \(snapshot.metadata.recordCount) app-owned records."
            sharedExport = export
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }

    private func selectPortableExport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            pendingImport = try PortableExportService.validatedSnapshot(from: Data(contentsOf: url))
            showImportConfirmation = true
        } catch let error as CocoaError where error.code == .userCancelled {
            statusMessage = "Import canceled. Your journal data was not changed."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func restorePortableExport() {
        guard let snapshot = pendingImport else { return }
        isWorking = true
        do {
            try BackupService.restore(snapshot, into: modelContext)
            statusMessage = "Portable export restored and verified: \(snapshot.metadata.recordCount) records."
            pendingImport = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }
}

struct TemporaryShareActivityView: UIViewControllerRepresentable {
    let export: TemporaryShareExport

    func makeCoordinator() -> TemporaryShareExport { export }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        makeActivityController()
    }

    func makeActivityController() -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [export.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { [export] _, _, _, _ in export.remove() }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: UIActivityViewController, coordinator: TemporaryShareExport) {
        coordinator.remove()
    }
}
