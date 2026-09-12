import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct BackupView: View {
    @Environment(\.modelContext) private var modelContext
    @AppStorage("lastSuccessfulBackupDate") private var lastSuccessfulBackupTime = 0.0
    @AppStorage("lastSuccessfulICloudBackupDate") private var lastSuccessfulICloudBackupTime = 0.0
    @AppStorage("mostRecentBackupFailureDate") private var mostRecentBackupFailureTime = 0.0
    @AppStorage("mostRecentBackupFailureMessage") private var mostRecentBackupFailureMessage = ""

    @State private var password = ""
    @State private var confirmation = ""
    @State private var sharedBackup: SharedBackup?
    @State private var iCloudDocument: EncryptedBackupDocument?
    @State private var pendingRestore: HealthJournalBackup?
    @State private var isChoosingBackup = false
    @State private var isExportingToICloud = false
    @State private var showRestoreConfirmation = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isWorking = false

    var body: some View {
        List {
            Section {
                if lastSuccessfulBackupTime == 0 {
                    LabeledContent("Last Successful Backup", value: "Never")
                } else {
                    LabeledContent(
                        "Last Successful Backup",
                        value: Date(timeIntervalSince1970: lastSuccessfulBackupTime)
                            .formatted(date: .abbreviated, time: .shortened)
                    )
                }

                if lastSuccessfulICloudBackupTime == 0 {
                    LabeledContent("Last iCloud Drive Backup", value: "Never")
                } else {
                    LabeledContent(
                        "Last iCloud Drive Backup",
                        value: Date(timeIntervalSince1970: lastSuccessfulICloudBackupTime)
                            .formatted(date: .abbreviated, time: .shortened)
                    )
                }

                if mostRecentBackupFailureTime != 0, !mostRecentBackupFailureMessage.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Most Recent Failure")
                            .font(.subheadline.weight(.semibold))
                        Text(Date(timeIntervalSince1970: mostRecentBackupFailureTime)
                            .formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(mostRecentBackupFailureMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            } footer: {
                Text("A backup contains application-owned journal data only. Apple Health data is not included.")
            }

            Section {
                SecureField("Backup Password", text: $password)
                    .textContentType(.newPassword)
                SecureField("Confirm Password", text: $confirmation)
                    .textContentType(.newPassword)
            } header: {
                Text("Encryption Password")
            } footer: {
                Text("Use at least 8 characters and keep this password safe. The app cannot recover a forgotten backup password.")
            }

            Section {
                Button {
                    createBackup()
                } label: {
                    Label("Back Up Now", systemImage: "externaldrive.badge.plus")
                }
                .disabled(isWorking || password.count < 8 || password != confirmation)

                Button {
                    prepareICloudBackup()
                } label: {
                    Label("Save to iCloud Drive", systemImage: "icloud.and.arrow.up")
                }
                .disabled(isWorking || password.count < 8 || password != confirmation)

                Button {
                    isChoosingBackup = true
                } label: {
                    Label("Restore Backup", systemImage: "arrow.counterclockwise")
                }
                .disabled(isWorking || password.count < 8)
            } footer: {
                Text("iCloud Drive uses Apple's Files picker. If iCloud is unavailable, cancel the picker and the journal continues working locally. Automatic backup remains off because backup passwords are not stored. Restore validates the archive before current data is replaced.")
            }

            if isWorking {
                Section { ProgressView("Working…") }
            }
            if let statusMessage {
                Section("Status") { Text(statusMessage).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Backup")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sharedBackup) { backup in
            BackupActivityView(items: [backup.url])
        }
        .fileImporter(
            isPresented: $isChoosingBackup,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false,
            onCompletion: selectRestoreFile
        )
        .fileExporter(
            isPresented: $isExportingToICloud,
            document: iCloudDocument,
            contentType: .data,
            defaultFilename: "HealthJournal-Backup-\(Date.now.formatted(.iso8601.year().month().day())).phjbackup",
            onCompletion: completeICloudExport
        )
        .alert("Restore This Backup?", isPresented: $showRestoreConfirmation) {
            Button("Cancel", role: .cancel) { pendingRestore = nil }
            Button("Replace Current Data", role: .destructive) { performRestore() }
        } message: {
            if let metadata = pendingRestore?.metadata {
                Text("Validated backup from \(metadata.createdAt.formatted(date: .abbreviated, time: .shortened)) containing \(metadata.recordCount) records. Current app data will be replaced.")
            }
        }
        .alert("Backup Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "The backup operation failed.")
        }
    }

    private func createBackup() {
        guard password == confirmation else {
            errorMessage = "The password confirmation does not match."
            return
        }
        isWorking = true
        do {
            let backup = try BackupService.capture(from: modelContext)
            let data = try BackupService.encryptedData(for: backup, password: password)
            let filename = "HealthJournal-Backup-\(Date.now.formatted(.iso8601.year().month().day()))"
            let url = try BackupService.writeVerifiedBackup(data, password: password, named: filename)
            lastSuccessfulBackupTime = backup.metadata.createdAt.timeIntervalSince1970
            statusMessage = "Verified encrypted backup: \(backup.metadata.recordCount) records."
            sharedBackup = SharedBackup(url: url)
            clearFailure()
        } catch {
            recordFailure(error)
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }

    private func prepareICloudBackup() {
        guard password == confirmation else {
            errorMessage = "The password confirmation does not match."
            return
        }
        isWorking = true
        do {
            let backup = try BackupService.capture(from: modelContext)
            let data = try BackupService.encryptedData(for: backup, password: password)
            _ = try BackupService.decryptAndValidate(data, password: password)
            iCloudDocument = EncryptedBackupDocument(data: data)
            isExportingToICloud = true
        } catch {
            recordFailure(error)
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }

    private func completeICloudExport(_ result: Result<URL, Error>) {
        defer { iCloudDocument = nil }
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let backup = try BackupService.decryptAndValidate(data, password: password)
            let now = Date.now.timeIntervalSince1970
            lastSuccessfulBackupTime = now

            let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey])
            if values?.isUbiquitousItem == true {
                lastSuccessfulICloudBackupTime = now
                statusMessage = "Verified encrypted iCloud Drive backup: \(backup.metadata.recordCount) records."
            } else {
                statusMessage = "Verified encrypted backup saved through Files. The selected location was not identified as iCloud Drive."
            }
            clearFailure()
        } catch let error as CocoaError where error.code == .userCancelled {
            statusMessage = "Backup canceled. Your journal data was not changed."
        } catch {
            recordFailure(error)
            errorMessage = error.localizedDescription
        }
    }

    private func selectRestoreFile(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            pendingRestore = try BackupService.decryptAndValidate(data, password: password)
            showRestoreConfirmation = true
        } catch {
            recordFailure(error)
            errorMessage = error.localizedDescription
        }
    }

    private func performRestore() {
        guard let backup = pendingRestore else { return }
        isWorking = true
        do {
            try BackupService.restore(backup, into: modelContext)
            statusMessage = "Restore completed and verified: \(backup.metadata.recordCount) records."
            pendingRestore = nil
            clearFailure()
        } catch {
            recordFailure(error)
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }

    private func recordFailure(_ error: Error) {
        mostRecentBackupFailureTime = Date.now.timeIntervalSince1970
        mostRecentBackupFailureMessage = error.localizedDescription
    }

    private func clearFailure() {
        mostRecentBackupFailureTime = 0
        mostRecentBackupFailureMessage = ""
    }
}

private struct EncryptedBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw BackupError.invalidContents
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct SharedBackup: Identifiable {
    let id = UUID()
    let url: URL
}

private struct BackupActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
