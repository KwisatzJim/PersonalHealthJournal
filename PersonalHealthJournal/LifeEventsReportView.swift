import SwiftData
import SwiftUI

struct LifeEventsReportView: View {
    @Query private var journalEvents: [JournalEvent]

    @State private var period = TimelineReportPeriod()

    var body: some View {
        let selectedRange = period.range(earliest: journalEvents.lazy
            .filter { $0.category != JournalEventCategory.originalHistoricalNote }
            .map(\.timestamp).min())
        let includedDates = selectedRange.reportDatesText
        let report = ReportDataEngine.generate(
            type: .lifeEvents,
            dateRange: selectedRange,
            source: ReportSourceData(journalEvents: journalEvents)
        )

        List {
            TimelineReportRangeSection(
                period: $period, range: selectedRange,
                footer: "The preview is generated on this iPhone. It includes every life event note for the selected dates, including notes you haven’t marked for a report."
            )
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
}

struct TimelineReportPeriod {
    var selection = ReportPeriod.last30Days
    var customStart = StatisticsDateRange.thirtyDays(endingOn: .now).start
    var customEnd = Date.now

    func range(earliest: @autoclosure () -> Date?) -> StatisticsDateRange {
        let calendar = Calendar.autoupdatingCurrent
        let today = Date.now
        switch selection {
        case .all:
            return StatisticsDateRange(
                start: calendar.startOfDay(for: min(earliest() ?? today, today)),
                end: StatisticsDateRange.lastDays(1, endingOn: today, calendar: calendar).end
            )
        case .last30Days, .sinceLastAppointment:
            return .thirtyDays(endingOn: today, calendar: calendar)
        case .last90Days:
            return .ninetyDays(endingOn: today, calendar: calendar)
        case .custom:
            return StatisticsDateRange(
                start: calendar.startOfDay(for: customStart),
                end: StatisticsDateRange.lastDays(1, endingOn: customEnd, calendar: calendar).end
            )
        }
    }
}

extension StatisticsDateRange {
    var reportDatesText: String {
        let first = start.formatted(date: .abbreviated, time: .omitted)
        let last = end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted)
        return "\(first) – \(last)"
    }
}

struct TimelineReportRangeSection: View {
    @Binding var period: TimelineReportPeriod
    let range: StatisticsDateRange
    let footer: String

    var body: some View {
        Section {
            Picker("Report Period", selection: $period.selection) {
                ForEach(ReportPeriod.allCases.filter { $0 != .sinceLastAppointment }) { option in
                    Text(option.label).tag(option)
                }
            }
            if period.selection == .custom {
                DatePicker("Start", selection: $period.customStart, in: ...period.customEnd, displayedComponents: .date)
                DatePicker("End", selection: $period.customEnd, in: period.customStart...Date.now, displayedComponents: .date)
            }
            LabeledContent("Included Dates", value: range.reportDatesText)
        } header: {
            Text("Report Range")
        } footer: {
            Text(footer)
        }
    }
}
