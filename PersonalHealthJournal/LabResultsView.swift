import SwiftUI

// Clinical records never enter ReportData, which also feeds AI analysis.
// Only the explicitly checked, displayed fields are added at the PDF boundary.
extension LabResult {
    var reportItem: ReportPDFItem {
        let ranges = referenceRanges.isEmpty ? ["Not supplied"] : referenceRanges
        let lines = [dateText, "Source · " + source, "Status · " + status]
            + ranges.map { "Reference range · " + $0 }
        return ReportPDFItem(title: name + " · " + value, detail: lines.joined(separator: "\n"))
    }
}

extension ReportPDFDocument {
    func addingLabs(_ labs: [LabResult]) -> Self {
        guard !labs.isEmpty else { return self }
        let section = ReportPDFSection(title: "Laboratory Results", items: labs.map(\.reportItem))
        return Self(title: title, dateRange: dateRange, sections: sections + [section])
    }

    static func laboratory(_ labs: [LabResult]) -> Self {
        Self(title: "Laboratory Results", dateRange: "Selected records from Apple Health", sections: [])
            .addingLabs(labs)
    }
}

struct LabSelection {
    private var range: StatisticsDateRange?
    private var selected: [LabResult] = []

    mutating func replace(with results: [LabResult], in range: StatisticsDateRange) {
        self.range = range
        selected = results.filter { $0.isInDateRange(range) }
    }

    func results(in range: StatisticsDateRange) -> [LabResult] {
        guard self.range == range else { return [] }
        return selected
    }

    mutating func reconcile(with available: [LabResult], in range: StatisticsDateRange) {
        guard self.range == range else { return }
        let retained = Self.retainedIDs(selected, in: available)
        selected.removeAll { !retained.contains($0.id) }
    }

    // Never silently transfer a checkmark to a corrected or replaced result.
    static func retainedIDs(_ existing: [LabResult], in available: [LabResult]) -> Set<String> {
        let original = Dictionary(grouping: existing, by: \.id)
        return Set(available.compactMap { original[$0.id] == [$0] ? $0.id : nil })
    }
}

struct ReportLabsSection: View {
    let range: StatisticsDateRange
    @Binding var selection: LabSelection
    @Environment(\.scenePhase) private var scenePhase
    @State private var choosing = false

    var body: some View {
        let included = selection.results(in: range)
        Section {
            Button(included.isEmpty ? "Choose Lab Results" : "Edit Lab Selection (\(included.count))") {
                choosing = true
            }
            ForEach(included) { result in
                LabItemView(item: result.reportItem)
            }
            if !included.isEmpty {
                Button("Remove All Lab Results", role: .destructive) { selection = LabSelection() }
            }
        } header: {
            Text("Laboratory results")
        } footer: {
            Text("Optional. Only the results shown here will appear in the PDF. Lab results are excluded from AI analysis.")
        }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                LabResultsView(range: range, existing: included, validate: { available in
                    // Cancel discards edits, but cannot restore a withdrawn result.
                    selection.reconcile(with: available, in: range)
                }, apply: { values in
                    selection.replace(with: values, in: range)
                })
            }
        }
        .onChange(of: range) {
            choosing = false
            selection = LabSelection()
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                choosing = false
                selection = LabSelection()
            }
        }
    }
}

struct LabResultsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var service = LabHealthService()
    @State private var history: LabHistory?
    @State private var loading = false
    @State private var requesting = false
    @State private var failed = false
    @State private var requestFailed = false
    @State private var refresh = UUID()
    @State private var query = ""
    @State private var checked = Set<String>()
    @State private var reviewed: LabReview?
    @State private var firstLoad = true

    private let range: StatisticsDateRange?
    private let existing: [LabResult]
    private let validate: (([LabResult]) -> Void)?
    private let apply: (([LabResult]) -> Void)?

    init(
        range: StatisticsDateRange? = nil, existing: [LabResult] = [],
        validate: (([LabResult]) -> Void)? = nil, apply: (([LabResult]) -> Void)? = nil
    ) {
        self.range = range
        self.existing = existing
        self.validate = validate
        self.apply = apply
    }

    private struct LabReview: Identifiable {
        let id = UUID()
        let results: [LabResult]
    }

    private func eligible(_ records: [LabResult]) -> [LabResult] {
        guard let range else { return records }
        return records.filter { $0.isInDateRange(range) }
    }

    var body: some View {
        let records = eligible(history?.results ?? [])
        let selected = records.filter { checked.contains($0.id) }
        let visible = records.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.source.localizedCaseInsensitiveContains(query)
        }
        List {
            accessSection
            if let history, service.isAvailable {
                if history.limited || history.skipped > 0 || records.count != history.results.count {
                    Section("Available records") {
                        if history.limited { Text("Apple Health limits the history available to this app.") }
                        if history.skipped > 0 {
                            Text("Records that could not be displayed: \(history.skipped). Review the originals in Health.")
                        }
                        if records.count != history.results.count {
                            Text("Results outside the report dates or without a usable collection or observation date are excluded. View all available dates in the standalone Laboratory Results report.")
                        }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    if visible.isEmpty {
                        Text(query.isEmpty ? "No results available. Check your connected providers, dates and access in Health." : "No matching tests or sources.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(visible) { record in
                        Button {
                            if !checked.insert(record.id).inserted { checked.remove(record.id) }
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: checked.contains(record.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(checked.contains(record.id) ? Color.accentColor : Color.secondary)
                                    .accessibilityHidden(true)
                                LabItemView(item: record.reportItem)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(loading || requesting)
                        .accessibilityValue(checked.contains(record.id) ? "Selected" : "Not selected")
                    }
                } header: {
                    Text(range?.reportDatesText ?? "All available dates")
                } footer: {
                    Text("Values and ranges come from the source record. This app does not classify results or convert units.")
                }
            }
        }
        .navigationTitle("Laboratory Results")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Test name or source")
        .toolbar {
            if apply != nil {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selected.isEmpty {
                Button {
                    reviewed = LabReview(results: selected)
                } label: {
                    Label("Review Selected Results (\(selected.count))", systemImage: "doc.text.magnifyingglass")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(loading || requesting || scenePhase != .active)
                .padding(.horizontal).padding(.vertical, 8)
                .background(.bar)
            } else if let apply, !existing.isEmpty, history != nil, !firstLoad {
                Button("Remove All Lab Results", role: .destructive) {
                    apply([])
                    dismiss()
                }
                .buttonStyle(.bordered)
                .disabled(loading || requesting || scenePhase != .active)
                .padding(.vertical, 8)
            }
        }
        .sheet(item: $reviewed) { review in
            reviewSheet(review.results)
        }
        .onChange(of: scenePhase) {
            // An inactive review must not outlive the readings it was built from.
            // Reload on return, retaining only unchanged, still-visible checks.
            if scenePhase != .active { reviewed = nil }
            if scenePhase == .background {
                history = nil
                checked.removeAll()
                firstLoad = false
                query = ""
            }
        }
        .task(id: scenePhase == .active && !requesting ? refresh : nil) {
            guard scenePhase == .active, !requesting else { return }
            guard service.isAvailable else {
                validate?([])
                history = nil
                checked.removeAll()
                return
            }
            let previous = firstLoad ? existing : (history?.results ?? []).filter { checked.contains($0.id) }
            loading = true
            failed = false
            do {
                let latest = try await service.load()
                guard !Task.isCancelled else { return }
                let available = eligible(latest.results)
                validate?(available)
                checked = LabSelection.retainedIDs(previous, in: available)
                history = latest
            } catch {
                guard !Task.isCancelled else { return }
                validate?([])
                history = nil
                checked.removeAll()
                failed = true
            }
            loading = false
            firstLoad = false
        }
    }

    private var accessSection: some View {
        Section {
            if service.isAvailable {
                Button("Request Lab Results Access") {
                    requesting = true
                    requestFailed = false
                    Task {
                        do { try await service.request() }
                        catch { requestFailed = true }
                        requesting = false
                        refresh = UUID()
                    }
                }
                .disabled(requesting || loading)
                if requestFailed {
                    Text("Couldn’t request access. Check Health Records permissions in Health or try requesting access again.")
                        .foregroundStyle(.secondary)
                }
                if requesting || loading {
                    ProgressView("Checking available lab records…")
                } else if failed {
                    Text("Couldn’t load laboratory results. Check Health Records access and try again.")
                    Button("Try Again") { refresh = UUID() }
                }
            } else {
                Text("Health Records are unavailable on this device.")
            }
        } header: {
            Text("Apple Health · Read only")
        } footer: {
            Text("Connect a provider in Apple Health first. Lab access is separate from other measurements. Results stay out of the journal database, backups and AI requests.")
        }
    }

    private func reviewSheet(_ results: [LabResult]) -> some View {
        NavigationStack {
            List {
                Section {
                    ForEach(results) { result in LabItemView(item: result.reportItem) }
                } header: {
                    Text(range?.reportDatesText ?? "Selected records from Apple Health")
                } footer: {
                    Text("Only the results above will be included. Check each result and its source before sharing.")
                }
                Section {
                    if let apply {
                        Button("Include in Report") {
                            apply(results)
                            reviewed = nil
                            dismiss()
                        }
                    } else {
                        ReportPDFExportButton(document: .laboratory(results))
                    }
                }
            }
            .navigationTitle("Review Lab Results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Back") { reviewed = nil } }
            }
        }
    }
}

private struct LabItemView: View {
    let item: ReportPDFItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title).font(.headline)
            if let detail = item.detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}
