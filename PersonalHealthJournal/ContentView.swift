import SwiftData
import SwiftUI

struct ContentView: View {
    @StateObject private var dailyCheckInDraft = DailyCheckInDraft()

    var body: some View {
        TabView {
            NavigationStack {
                HomeView(dailyCheckInDraft: dailyCheckInDraft)
            }
            .tabItem {
                Label("Home", systemImage: "house")
            }

            NavigationStack {
                HistoryView(dailyCheckInDraft: dailyCheckInDraft)
            }
            .tabItem {
                Label("History", systemImage: "clock")
            }

            NavigationStack {
                TrendsView()
            }
            .tabItem {
                Label("Trends", systemImage: "chart.xyaxis.line")
            }

            NavigationStack {
                ReportsView()
            }
            .tabItem {
                Label("Reports", systemImage: "doc.text")
            }

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label("Settings", systemImage: "gearshape")
            }
        }
    }
}

private struct SettingsView: View {
    @AppStorage("saveCompatibleSymptomsToAppleHealth") private var saveCompatibleSymptoms = false
    @AppStorage("saveOverallMoodToAppleHealth") private var saveOverallMood = false
    @StateObject private var healthKit = HealthKitService()
    @State private var isRequestingWriteAccess = false
    @State private var isRequestingMoodAccess = false
    @State private var permissionMessage: String?
    @AppStorage("requireFaceIDToOpenApp") private var requireFaceID = false
    @EnvironmentObject private var appLock: AppLockController
    @State private var biometricAvailability = BiometricAvailability(
        isAvailable: false,
        name: "Face ID",
        message: "Checking biometric availability…"
    )
    @State private var isChangingPrivacyLock = false
    @State private var privacyMessage: String?

    var body: some View {
        List {
            Section {
                NavigationLink("Health Data") {
                    HealthDataView()
                }

                NavigationLink("Data Sources") {
                    DataSourcesView()
                }

                Toggle("Save compatible symptoms to Apple Health", isOn: $saveCompatibleSymptoms)
                    .disabled(isRequestingWriteAccess || !healthKit.isAvailable)
                    .onChange(of: saveCompatibleSymptoms) {
                        guard saveCompatibleSymptoms else { return }
                        requestWriteAccess()
                    }

                Toggle("Save Overall Mood to Apple Health", isOn: $saveOverallMood)
                    .disabled(isRequestingMoodAccess || !healthKit.supportsStateOfMind)
                    .onChange(of: saveOverallMood) {
                        guard saveOverallMood else { return }
                        requestMoodWriteAccess()
                    }
            } header: {
                Text("Apple Health")
            } footer: {
                Text("Writing is off by default. Supported built-in symptoms: Headache, Dizziness / Vertigo, Fatigue, and Nausea. Overall Mood can be copied to State of Mind on iOS 18 or later. All other mental-state fields and custom symptoms remain local.")
            }

            Section("Journal") {
                NavigationLink("Symptoms") {
                    SymptomCatalogView()
                }

                NavigationLink("Medications") {
                    MedicationListView()
                }
            }

            Section("AI & Privacy") {
                NavigationLink("AI Provider Availability") {
                    AIProviderAvailabilityView()
                }
            }

            Section("Backup") {
                NavigationLink("Back Up and Restore") {
                    BackupView()
                }

                NavigationLink("Portable Export") {
                    PortableExportView()
                }
            }

            Section("Data Removal") {
                NavigationLink {
                    DeleteAllDataView()
                } label: {
                    Text("Delete All App Data")
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle("Require Face ID to Open App", isOn: privacyLockBinding)
                    .disabled(isChangingPrivacyLock || (!requireFaceID && !biometricAvailability.isAvailable))
                Text(biometricAvailability.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Privacy Lock")
            } footer: {
                Text("Off by default. When enabled, the app locks after it moves to the background. Cancelling or failing authentication leaves your data unchanged.")
            }
        }
        .navigationTitle("Settings")
        .task {
            biometricAvailability = appLock.availability()
            if saveCompatibleSymptoms {
                await ensureSymptomWriteAccess()
            }
            if saveOverallMood {
                await ensureMoodWriteAccess()
            }
        }
        .alert("Apple Health Access", isPresented: permissionAlertIsPresented) {
            Button("OK") { permissionMessage = nil }
        } message: {
            Text(permissionMessage ?? "Apple Health write access was not enabled.")
        }
        .alert("Privacy Lock", isPresented: privacyAlertIsPresented) {
            Button("OK") { privacyMessage = nil }
        } message: {
            Text(privacyMessage ?? "The privacy lock setting was not changed.")
        }
    }

    private var permissionAlertIsPresented: Binding<Bool> {
        Binding(
            get: { permissionMessage != nil },
            set: { if !$0 { permissionMessage = nil } }
        )
    }

    private var privacyAlertIsPresented: Binding<Bool> {
        Binding(get: { privacyMessage != nil }, set: { if !$0 { privacyMessage = nil } })
    }

    private var privacyLockBinding: Binding<Bool> {
        Binding(
            get: { requireFaceID },
            set: { requestedValue in
                if requestedValue {
                    enablePrivacyLock()
                } else {
                    requireFaceID = false
                }
            }
        )
    }

    private func enablePrivacyLock() {
        guard biometricAvailability.isAvailable else {
            privacyMessage = biometricAvailability.message
            return
        }
        isChangingPrivacyLock = true
        Task {
            let authenticated = await appLock.authenticate()
            requireFaceID = authenticated
            isChangingPrivacyLock = false
            if !authenticated {
                privacyMessage = appLock.message ?? "Authentication was not completed. The setting remains off."
            }
        }
    }

    private func requestWriteAccess() {
        isRequestingWriteAccess = true
        Task {
            await ensureSymptomWriteAccess()
        }
    }

    private func ensureSymptomWriteAccess() async {
        isRequestingWriteAccess = true
        let authorized = await healthKit.requestSymptomWriteAccess()
        isRequestingWriteAccess = false
        if !authorized {
            saveCompatibleSymptoms = false
            permissionMessage = "Write access was not granted for any supported symptom. The setting remains off, and journal entries will continue to save locally."
        }
    }

    private func requestMoodWriteAccess() {
        isRequestingMoodAccess = true
        Task {
            await ensureMoodWriteAccess()
        }
    }

    private func ensureMoodWriteAccess() async {
        isRequestingMoodAccess = true
        let authorized = await healthKit.requestStateOfMindWriteAccess()
        isRequestingMoodAccess = false
        if !authorized {
            saveOverallMood = false
            permissionMessage = "State of Mind write access was not granted. The setting remains off, and Overall Mood will continue to save locally."
        }
    }
}

private struct AIProviderAvailabilityView: View {
    @State private var availability = AIProviderAvailability.current

    var body: some View {
        List {
            Section {
                providerRow(
                    title: "Local Journal Analysis",
                    isAvailable: true,
                    detail: "Always available. Processing stays inside the app."
                )
                providerRow(
                    title: "On-device Apple Intelligence",
                    isAvailable: availability.onDeviceApple,
                    detail: availability.onDeviceAppleExplanation
                        ?? "Available for requests that fit the on-device context."
                )
                providerRow(
                    title: "Apple Private Cloud Compute",
                    isAvailable: availability.privateCloudCompute,
                    detail: availability.privateCloudComputeExplanation
                        ?? "Available for larger Apple Intelligence requests."
                )
                providerRow(
                    title: "ChatGPT",
                    isAvailable: availability.chatGPT,
                    detail: availability.chatGPT
                        ? "Configured, but used only after a separate review and approval."
                        : "Not configured in this version of the app."
                )
            } header: {
                Text("Processing Tiers")
            } footer: {
                Text("Automatic processing prefers local and Apple options. It never sends information to ChatGPT because another provider failed.")
            }

            Section("Connectivity") {
                Label {
                    LabeledContent("Network", value: availability.network ? "Connected" : "Offline")
                } icon: {
                    Image(systemName: availability.network ? "wifi" : "wifi.slash")
                        .foregroundStyle(availability.network ? .green : .secondary)
                }
            }
        }
        .navigationTitle("AI Availability")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshAfterMonitorStarts() }
        .refreshable { availability = .current }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    availability = .current
                }
            }
        }
    }

    private func providerRow(title: String, isAvailable: Bool, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: isAvailable ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(.primary, isAvailable ? .green : .secondary)
            Text(isAvailable ? "Available" : "Unavailable")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isAvailable ? .green : .secondary)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    private func refreshAfterMonitorStarts() async {
        try? await Task.sleep(for: .milliseconds(300))
        availability = .current
    }
}

private struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var today = Calendar.current.startOfDay(for: .now)
    @State private var loadedDay: Date?
    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptoms: [SymptomDefinition]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]

    @ObservedObject var dailyCheckInDraft: DailyCheckInDraft
    @StateObject private var healthKit = HealthKitService()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 12) {
                    NavigationLink {
                        DailyCheckInView(draft: dailyCheckInDraft)
                    } label: {
                        Text("Daily Check-In")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint("Opens today’s check-in. Unfinished answers are preserved when you leave the screen.")

                    NavigationLink {
                        LogSymptomView()
                    } label: {
                        Text("Log a Symptom")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Choose a symptom and record its severity")

                    NavigationLink {
                        LogEventView()
                    } label: {
                        Text("Log Event")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)

                    NavigationLink {
                        HistoricalEntryView(dailyCheckInDraft: dailyCheckInDraft)
                    } label: {
                        Label("Add Historical Entry", systemImage: "calendar.badge.plus")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)

                WeeklyInsightsView()

                VStack(alignment: .leading, spacing: 12) {
                    Text("TODAY")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    if timelineItems.isEmpty {
                        Text("No entries today.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                            .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(timelineItems) { item in
                                NavigationLink {
                                    timelineDestination(for: item)
                                } label: {
                                    TimelineRow(item: item)
                                }
                                .buttonStyle(.plain)

                                if item.id != timelineItems.last?.id {
                                    Divider()
                                        .padding(.leading, 76)
                                }
                            }
                        }
                        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .frame(maxWidth: 600)
            .padding()
        }
        .navigationTitle("Personal Health Journal")
        .onAppear { today = Calendar.current.startOfDay(for: .now) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            today = Calendar.current.startOfDay(for: .now)
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active { today = Calendar.current.startOfDay(for: .now) }
        }
        .task(id: scenePhase == .active ? today : nil) {
            loadedDay = nil
            guard scenePhase == .active else { return }
            let requestedDay = today
            await healthKit.loadTimeline(for: requestedDay)
            if !Task.isCancelled { loadedDay = requestedDay }
        }
    }

    private var timelineItems: [TodayTimelineItem] {
        let calendar = Calendar.autoupdatingCurrent
        var items = checkIns.compactMap { checkIn -> TodayTimelineItem? in
            guard calendar.isDateInToday(checkIn.entryDate) else { return nil }

            return TodayTimelineItem(
                id: "check-in-\(checkIn.id)",
                timestamp: checkIn.createdAt,
                title: "Daily Check-In",
                detail: nil,
                source: "User Log",
                symbol: "checkmark.circle",
                destination: .checkIn(checkIn)
            )
        }

        for episode in episodes where calendar.isDateInToday(episode.startDate) {
            items.append(
                TodayTimelineItem(
                    id: "episode-start-\(episode.id)",
                    timestamp: episode.startDate,
                    title: symptomName(for: episode),
                    detail: severityLabel(initialSeverity(for: episode)),
                    source: "User Log",
                    symbol: "waveform.path.ecg",
                    destination: .episode(episode)
                )
            )
        }

        for change in changes
        where calendar.isDateInToday(change.timestamp) &&
            change.note == nil &&
            !isInitialChange(change) {
            guard let episode = episodes.first(where: { $0.id == change.episodeID }) else {
                continue
            }

            items.append(
                TodayTimelineItem(
                    id: "symptom-change-\(change.id)",
                    timestamp: change.timestamp,
                    title: symptomName(for: episode),
                    detail: severityLabel(change.severity),
                    source: "User Log",
                    symbol: "arrow.triangle.2.circlepath",
                    destination: .episode(episode)
                )
            )
        }

        for episode in episodes {
            guard let endDate = episode.endDate, calendar.isDateInToday(endDate) else {
                continue
            }

            items.append(
                TodayTimelineItem(
                    id: "episode-end-\(episode.id)",
                    timestamp: endDate,
                    title: symptomName(for: episode),
                    detail: "Ended",
                    source: "User Log",
                    symbol: "stop.circle",
                    destination: .episode(episode)
                )
            )
        }

        for summary in healthKit.timelineSummaries where scenePhase == .active && loadedDay == today {
            items.append(
                TodayTimelineItem(
                    id: summary.id,
                    timestamp: summary.timestamp,
                    title: summary.title,
                    detail: summary.detail,
                    source: "Apple Health",
                    symbol: "heart.fill",
                    destination: .healthData
                )
            )
        }

        return items.sorted { $0.timestamp > $1.timestamp }
    }

    @ViewBuilder
    private func timelineDestination(for item: TodayTimelineItem) -> some View {
        switch item.destination {
        case let .checkIn(checkIn):
            DailyCheckInView(
                draft: dailyCheckInDraft,
                initialDate: checkIn.entryDate
            )
        case let .episode(episode):
            SymptomEpisodeDetailView(
                episode: episode,
                symptomName: symptomName(for: episode)
            )
        case .healthData:
            HealthDataView()
        }
    }

    private func symptomName(for episode: SymptomEpisode) -> String {
        symptoms.first { $0.id == episode.symptomDefinitionID }?.name ?? "Archived Symptom"
    }

    private func initialSeverity(for episode: SymptomEpisode) -> Int {
        episode.initialRating(in: changes)?.severity ?? 0
    }

    private func isInitialChange(_ change: SymptomChange) -> Bool {
        guard let episode = episodes.first(where: { $0.id == change.episodeID }) else {
            return false
        }

        return change.timestamp == episode.startDate && episode.initialRating(in: changes)?.id == change.id
    }

    private func severityLabel(_ severity: Int) -> String {
        switch severity {
        case 1: "Mild"
        case 2: "Moderate"
        case 3: "Severe"
        default: "Unknown Severity"
        }
    }
}

private struct TimelineRow: View {
    let item: TodayTimelineItem

    var body: some View {
        ViewThatFits(in: .horizontal) {
            horizontalRow
            verticalRow
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens this entry")
        .contentShape(Rectangle())
        .padding(.horizontal)
        .padding(.vertical, 12)
    }

    private var horizontalRow: some View {
        HStack(spacing: 12) {
            Text(item.timestamp.formatted(date: .omitted, time: .shortened))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)

            Image(systemName: item.symbol)
                .foregroundStyle(.tint)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if let detail = item.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(item.source)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
    }

    private var verticalRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title)
            Text([item.timestamp.formatted(date: .omitted, time: .shortened), item.detail, item.source]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accessibilityText: String {
        [item.title, item.detail, item.source, item.timestamp.formatted(date: .omitted, time: .shortened)]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

private struct TodayTimelineItem: Identifiable {
    enum Destination {
        case checkIn(DailyCheckIn)
        case episode(SymptomEpisode)
        case healthData
    }

    let id: String
    let timestamp: Date
    let title: String
    let detail: String?
    let source: String
    let symbol: String
    let destination: Destination
}

private struct PlaceholderView: View {
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "hammer")
                .font(.largeTitle)
                .foregroundStyle(.secondary)

            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding()
        .navigationTitle(title)
    }
}
