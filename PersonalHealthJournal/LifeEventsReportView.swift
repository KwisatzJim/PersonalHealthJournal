import SwiftData
import SwiftUI

struct LifeEventsReportView: View {
    @Query private var journalEvents: [JournalEvent]

    @State private var period = ReportPeriod.last30Days
    @State private var customStart = StatisticsDateRange.thirtyDays(endingOn: .now).start
    @State private var customEnd = Date.now

    var body: some View {
        let selectedRange = dateRange
        let includedDates = dateRangeText(for: selectedRange)
        let report = ReportDataEngine.generate(
            type: .lifeEvents,
            dateRange: selectedRange,
            source: ReportSourceData(journalEvents: journalEvents)
        )

        List {
            rangeSection(includedDates: includedDates)
            eventsSection(report.notableEvents)
            Section {
                ReportPDFExportButton(document: .from(report: report, dateRange: includedDates))
                    .disabled(report.notableEvents.isEmpty)
            } footer: {
                Text("The PDF includes every event and note shown above. Generating it opens the iOS share sheet.")
            }
        }
        .navigationTitle(ReportType.lifeEvents.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rangeSection(includedDates: String) -> some View {
        Section {
            Picker("Report Period", selection: $period) {
                ForEach(ReportPeriod.allCases.filter { $0 != .sinceLastAppointment }) { option in
                    Text(option.label).tag(option)
                }
            }
            if period == .custom {
                DatePicker("Start", selection: $customStart, in: ...customEnd, displayedComponents: .date)
                DatePicker("End", selection: $customEnd, in: customStart...Date.now, displayedComponents: .date)
            }
            LabeledContent("Included Dates", value: includedDates)
        } header: {
            Text("Report Range")
        } footer: {
            Text("The preview is generated on this iPhone. It includes every life event note for the selected dates, including notes you haven’t marked for a report.")
        }
    }

    private func eventsSection(_ events: [ReportEvent]) -> some View {
        Section("Life Events") {
            LabeledContent("Events Recorded", value: events.count.formatted())
            if events.isEmpty {
                Text("No life events were recorded in this period.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(events) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.title)
                            .font(.headline)
                        Text(event.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let impact = event.impact {
                            LabeledContent("Impact / Severity", value: impactLabel(impact))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if let notes = event.detail {
                            Text(notes)
                        }
                    }
                }
            }
        }
    }

    private var dateRange: StatisticsDateRange {
        let calendar = Calendar.autoupdatingCurrent
        switch period {
        case .all:
            return .allHistory(journalEvents: journalEvents, lifeEventsOnly: true)
        case .last30Days, .sinceLastAppointment:
            return .thirtyDays(endingOn: .now, calendar: calendar)
        case .last90Days:
            return .ninetyDays(endingOn: .now, calendar: calendar)
        case .custom:
            return StatisticsDateRange(
                start: calendar.startOfDay(for: customStart),
                end: StatisticsDateRange.lastDays(1, endingOn: customEnd, calendar: calendar).end
            )
        }
    }

    private func dateRangeText(for range: StatisticsDateRange) -> String {
        let start = range.start.formatted(date: .abbreviated, time: .omitted)
        let end = range.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted)
        return "\(start) – \(end)"
    }
}
