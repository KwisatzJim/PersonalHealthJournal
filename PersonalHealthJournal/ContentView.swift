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
                PlaceholderView(title: "Reports", message: "Your health reports will appear here.")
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
    var body: some View {
        List {
            Section("Apple Health") {
                NavigationLink("Health Data") {
                    HealthDataView()
                }
            }

            Section("Journal") {
                NavigationLink("Symptoms") {
                    SymptomCatalogView()
                }

                NavigationLink("Medications") {
                    MedicationListView()
                }
            }
        }
        .navigationTitle("Settings")
    }
}

private struct HomeView: View {
    @Query private var checkIns: [DailyCheckIn]
    @Query private var symptoms: [SymptomDefinition]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]

    @ObservedObject var dailyCheckInDraft: DailyCheckInDraft

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 12) {
                    NavigationLink {
                        DailyCheckInView(draft: dailyCheckInDraft)
                    } label: {
                        Text("Daily Check-In")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    NavigationLink {
                        LogSymptomView()
                    } label: {
                        Text("Log a Symptom")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    NavigationLink {
                        LogEventView()
                    } label: {
                        Text("Log Event")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    NavigationLink {
                        HistoricalEntryView(dailyCheckInDraft: dailyCheckInDraft)
                    } label: {
                        Label("Add Historical Entry", systemImage: "calendar.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)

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
                    symbol: "stop.circle",
                    destination: .episode(episode)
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
        }
    }

    private func symptomName(for episode: SymptomEpisode) -> String {
        symptoms.first { $0.id == episode.symptomDefinitionID }?.name ?? "Archived Symptom"
    }

    private func initialSeverity(for episode: SymptomEpisode) -> Int {
        changes
            .filter { $0.episodeID == episode.id }
            .min { $0.timestamp < $1.timestamp }?
            .severity ?? 0
    }

    private func isInitialChange(_ change: SymptomChange) -> Bool {
        guard let episode = episodes.first(where: { $0.id == change.episodeID }) else {
            return false
        }

        return change.timestamp == episode.startDate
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
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.horizontal)
        .padding(.vertical, 12)
    }
}

private struct TodayTimelineItem: Identifiable {
    enum Destination {
        case checkIn(DailyCheckIn)
        case episode(SymptomEpisode)
    }

    let id: String
    let timestamp: Date
    let title: String
    let detail: String?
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
