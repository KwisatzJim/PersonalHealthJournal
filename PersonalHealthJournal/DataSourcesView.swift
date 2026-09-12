import SwiftData
import SwiftUI

struct DataSourcesView: View {
    @Query private var checkIns: [DailyCheckIn]
    @Query private var observations: [DailySymptomObservation]
    @Query private var episodes: [SymptomEpisode]
    @Query private var medicationEvents: [MedicationEvent]
    @Query private var journalEvents: [JournalEvent]

    @StateObject private var healthKit = HealthKitService()
    @State private var selectedRange = DataSourceRange.thirtyDays

    var body: some View {
        List {
            Section {
                Picker("Date Range", selection: $selectedRange) {
                    ForEach(DataSourceRange.allCases) { range in
                        Text(range.title).tag(range)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Your Logs") {
                LabeledContent("Daily Check-Ins", value: dayText(checkInDayCount))
                LabeledContent("Symptom Events", value: "\(symptomEventCount)")
                LabeledContent("Significant Events", value: "\(significantEventCount)")
                LabeledContent("Medication Events", value: "\(medicationEventCount)")
            }

            Section {
                if healthKit.isLoadingAvailability {
                    ProgressView("Checking Apple Health…")
                } else {
                    ForEach(healthKit.availability) { item in
                        LabeledContent(item.label, value: item.valueText)
                    }
                }
            } header: {
                Text("Apple Health")
            } footer: {
                Text("These counts show available evidence only. They do not interpret your health. Apple Health access is controlled in Settings → Health Data.")
            }
        }
        .navigationTitle("Data Sources")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: selectedRange) {
            await healthKit.loadAvailability(in: dateRange)
        }
    }

    private var dateRange: StatisticsDateRange {
        StatisticsDateRange.lastDays(selectedRange.rawValue, endingOn: .now)
    }

    private var checkInsInRange: [DailyCheckIn] {
        checkIns.filter { dateRange.contains($0.entryDate) }
    }

    private var checkInDayCount: Int {
        StatisticsEngine.symptomDayCount(
            timestamps: checkInsInRange.map(\.entryDate), in: dateRange
        )
    }

    private var symptomEventCount: Int {
        let checkInIDs = Set(checkInsInRange.map(\.id))
        let dailyEvents = observations.filter {
            checkInIDs.contains($0.checkInID) && $0.severity > 0
        }.count
        let episodeEvents = episodes.filter { dateRange.contains($0.startDate) }.count
        return dailyEvents + episodeEvents
    }

    private var significantEventCount: Int {
        journalEvents.filter { dateRange.contains($0.timestamp) }.count
    }

    private var medicationEventCount: Int {
        medicationEvents.filter { dateRange.contains($0.timestamp) }.count
    }

    private func dayText(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(count) days"
    }
}

private enum DataSourceRange: Int, CaseIterable, Identifiable {
    case sevenDays = 7
    case thirtyDays = 30
    case ninetyDays = 90

    var id: Int { rawValue }
    var title: String { "\(rawValue) Days" }
}
