import SwiftData
import SwiftUI

struct AppointmentPreparationView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Query private var definitions: [SymptomDefinition]
    @Query private var checkIns: [DailyCheckIn]
    @Query private var observations: [DailySymptomObservation]
    @Query private var episodes: [SymptomEpisode]
    @Query private var changes: [SymptomChange]
    @Query private var medications: [Medication]
    @Query private var medicationEvents: [MedicationEvent]
    @Query private var dosePeriods: [MedicationDosePeriod]
    @Query private var events: [JournalEvent]
    @AppStorage("pcpLastAppointment") private var primaryCareDate = 0.0
    @AppStorage("psychiatryLastAppointment") private var psychiatryDate = 0.0
    @State private var today = Date.now
    @State private var visit = StatisticsDateRange.thirtyDays(endingOn: .now).start
    @State private var includeHealth = false
    @State private var loadedRange: StatisticsDateRange?
    @State private var snapshot: HealthKitSnapshot?
    @StateObject private var healthKit = HealthKitService()

    var body: some View {
        let range = AppointmentSummary.range(since: visit, today: today)
        let request = includeHealth && scenePhase == .active ? range : nil
        let summary = AppointmentSummary(
            range: range, definitions: definitions, checkIns: checkIns, observations: observations,
            episodes: episodes, changes: changes, medications: medications, medicationEvents: medicationEvents,
            dosePeriods: dosePeriods, events: events, health: request != nil && loadedRange == range ? snapshot : nil
        )
        AppointmentChoices(
            summary: summary, questions: events.filter { AppointmentQuestion.matches($0.category) },
            visit: $visit, primaryCareDate: primaryCareDate, psychiatryDate: psychiatryDate,
            includeHealth: $includeHealth, loadingHealth: includeHealth && (scenePhase != .active || loadedRange != range)
        )
        .navigationTitle("Appointment Preparation")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { today = .now }
        .onChange(of: scenePhase) { if scenePhase == .active { today = .now } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .task(id: request) {
            snapshot = nil
            loadedRange = nil
            guard let request else { return }
            let result = await healthKit.reportSnapshot(in: request)
            guard !Task.isCancelled else { return }
            snapshot = result
            loadedRange = request
        }
    }
}

private struct AppointmentChoices: View {
    @Environment(\.scenePhase) private var scenePhase
    let summary: AppointmentSummary
    let questions: [JournalEvent]
    @Binding var visit: Date
    let primaryCareDate: Double
    let psychiatryDate: Double
    @Binding var includeHealth: Bool
    let loadingHealth: Bool

    private struct QuestionSheet: Identifiable {
        let id = UUID()
        let event: JournalEvent?
    }

    private struct Preview: Identifiable {
        let id = UUID()
        let document: ReportPDFDocument
        let includesLabs: Bool
    }

    @State private var selected = Set<String>()
    @State private var labs = LabSelection()
    @State private var questionSheet: QuestionSheet?
    @State private var preview: Preview?

    var body: some View {
        let availability = AppointmentAvailability(items: summary.items, loadingHealth: loadingHealth)
        let included = selected.intersection(availability.ids)
        let results = labs.results(in: summary.range)
        let includedCount = included.count + results.count
        List {
            visitSection
            ForEach(AppointmentSummary.Category.allCases) { category in
                let items = summary.items.filter { $0.category == category }
                if category == .questions || category == .health || !items.isEmpty {
                    choices(category, items: items)
                }
            }
            ReportLabsSection(range: summary.range, selection: $labs)
            if !summary.items.contains(where: { $0.category != .questions && $0.category != .health }) {
                Section {
                    Text("No journal changes to review. Choose an earlier date or add a question.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                preview = Preview(document: summary.document(selecting: included).addingLabs(results),
                                  includesLabs: !results.isEmpty)
            } label: {
                Label("Review Selection (\(includedCount))", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .disabled(includedCount == 0 || (loadingHealth && !selected.isSubset(of: included)))
            .padding(.horizontal).padding(.vertical, 8)
            .background(.bar)
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                if preview?.includesLabs == true { preview = nil }
                labs = LabSelection()
            }
        }
        .onChange(of: summary.range) {
            // A different visit changes the meaning of each summary.
            selected.formIntersection(summary.items.filter { $0.category == .questions }.map(\.id))
        }
        .onChange(of: availability) { selected = availability.retaining(selected) }
        .sheet(item: $questionSheet) { sheet in
            AppointmentQuestionEditor(event: sheet.event)
        }
        .sheet(item: $preview) { snapshot in
            AppointmentPreview(document: snapshot.document)
        }
    }

    private var visitSection: some View {
        Section {
            DatePicker("Last visit", selection: $visit, in: ...Date.now, displayedComponents: .date)
            if primaryCareDate > 0 || psychiatryDate > 0 {
                Menu("Use a saved visit date") {
                    shortcut("Primary Care", timestamp: primaryCareDate)
                    shortcut("Psychiatry", timestamp: psychiatryDate)
                }
            }
            LabeledContent("Included dates", value: summary.range.reportDatesText)
        } header: {
            Text("Prepare for your visit")
        } footer: {
            Text("Set your last visit date. The default covers 30 days through today. Ratings include the preceding period for context. Changing the date keeps only your question selections.")
        }
    }

    @ViewBuilder private func shortcut(_ title: String, timestamp: Double) -> some View {
        let date = Date(timeIntervalSince1970: timestamp)
        if timestamp > 0 && date <= .now {
            Button(title + " · " + date.formatted(date: .abbreviated, time: .omitted)) { visit = date }
        }
    }

    private func choices(_ category: AppointmentSummary.Category, items: [AppointmentSummary.Item]) -> some View {
        let ids = Set(items.map(\.id))
        let allSelected = ids.isSubset(of: selected)
        return Section {
            if category == .questions {
                Button("Add Question", systemImage: "plus.circle") {
                    questionSheet = QuestionSheet(event: nil)
                }
            }
            if category == .health {
                Toggle("Show Apple Health summaries", isOn: $includeHealth)
                if loadingHealth {
                    ProgressView("Loading available readings…")
                } else if includeHealth && items.isEmpty {
                    Text("No summaries available for these dates. Check access in Settings → Health Data.")
                        .foregroundStyle(.secondary)
                }
            }
            if items.count > 1 {
                Button(allSelected ? "Clear Section" : "Select Section") {
                    if allSelected { selected.subtract(ids) } else { selected.formUnion(ids) }
                }
                .accessibilityHint(category.title)
            }
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        if !selected.insert(item.id).inserted { selected.remove(item.id) }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(selected.contains(item.id) ? Color.accentColor : Color.secondary)
                                .accessibilityHidden(true)
                            AppointmentText(title: item.title, detail: item.detail)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(selected.contains(item.id) ? "Included" : "Excluded")
                    if category == .questions,
                       let event = questions.first(where: { AppointmentSummary.questionID($0.id) == item.id }) {
                        Button {
                            questionSheet = QuestionSheet(event: event)
                        } label: {
                            Image(systemName: "pencil").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Edit question, " + item.title)
                    }
                }
            }
        } header: {
            Text(category.title)
        } footer: {
            switch category {
            case .questions:
                Text("Questions stay in your journal until deleted, regardless of the visit date. Select each question you want in this PDF.")
            case .events, .medications:
                Text("Selecting an item includes its displayed notes, even if it was not marked for another report.")
            case .health:
                Text("Optional. Review available summaries on this device, then choose what to include.")
            case .symptoms, .function:
                Text("Missing days are excluded. Numeric changes require ratings on every day in both periods.")
            }
        }
    }
}

private struct AppointmentText: View {
    let title: String
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AppointmentPreview: View {
    @Environment(\.dismiss) private var dismiss
    let document: ReportPDFDocument

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(document.title).font(.headline)
                    Text(document.dateRange)
                } footer: {
                    Text("The PDF includes only the items shown here. Generate PDF opens the share sheet.")
                }
                ForEach(document.sections.indices, id: \.self) { index in
                    let section = document.sections[index]
                    Section(section.title) {
                        ForEach(section.items.indices, id: \.self) { row in
                            let item = section.items[row]
                            AppointmentText(title: item.title, detail: item.detail)
                        }
                    }
                }
                Section { ReportPDFExportButton(document: document) }
            }
            .navigationTitle("Review Appointment PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { dismiss() }
                }
            }
        }
    }
}
