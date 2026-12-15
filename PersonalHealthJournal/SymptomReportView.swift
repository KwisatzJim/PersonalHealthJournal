import SwiftData
import SwiftUI

struct SymptomReportView: View {
    @Query private var definitions: [SymptomDefinition]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @Query private var checkIns: [DailyCheckIn]
    @Query private var observations: [DailySymptomObservation]

    @State private var period = TimelineReportPeriod()

    var body: some View {
        let entries = SymptomReportEntry.entries(
            definitions: definitions,
            episodes: episodes,
            changes: changes,
            checkIns: checkIns,
            observations: observations
        )
        let range = period.range(earliest: entries.first?.date)
        let includedEntries = entries.filter { range.contains($0.date) }

        List {
            TimelineReportRangeSection(
                period: $period,
                range: range,
                footer: "This preview is generated on your iPhone. It includes full symptom notes, including unmarked notes, and Daily Check-In symptom ratings above zero. General check-in notes are excluded."
            )
            entriesSection(includedEntries)
            Section {
                ReportPDFExportButton(document: .symptoms(
                    entries: includedEntries,
                    dateRange: range.reportDatesText
                ))
                .disabled(includedEntries.isEmpty)
            } footer: {
                Text("The PDF includes every symptom entry and note shown above. Generating it opens the iOS share sheet.")
            }
        }
        .navigationTitle("Symptom Report")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func entriesSection(_ entries: [SymptomReportEntry]) -> some View {
        Section("Symptoms") {
            LabeledContent("Entries", value: entries.count.formatted())
            if entries.isEmpty {
                Text("No symptom entries to report for this period.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name)
                            .font(.headline)
                        Text(entry.timestampText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        LabeledContent("Severity", value: entry.severityText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let notes = entry.notes {
                            Text(notes)
                        }
                    }
                }
            }
        }
    }
}
