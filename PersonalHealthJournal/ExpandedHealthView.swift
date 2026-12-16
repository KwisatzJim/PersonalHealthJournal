import SwiftUI

struct ExpandedHealthView: View {
    var body: some View {
        List {
            Section {
                ForEach(ExpandedMetric.allCases) { metric in
                    NavigationLink(metric.label) {
                        MeasurementHistoryView(metric: metric)
                    }
                }
            } header: {
                Text("Apple Health measurements")
            } footer: {
                Text("Choose a measurement to review its history or request read access. These readings stay in Apple Health. You can change permissions in the Health app.")
            }
        }
        .navigationTitle("Mobility & Fitness")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MeasurementHistoryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var service = ExpandedHealthService()
    let metric: ExpandedMetric

    @State private var days = 90
    @State private var history: ExpandedHistory?
    @State private var requesting = false
    @State private var requestFailed = false
    @State private var loadFailed = false
    @State private var refresh = UUID()

    var body: some View {
        List {
            Section {
                Button("Request Read Access") {
                    requesting = true
                    requestFailed = false
                    Task {
                        do { try await service.request(metric) }
                        catch { requestFailed = true }
                        requesting = false
                        reload()
                    }
                }
                .disabled(requesting || !service.isAvailable)
                if requestFailed {
                    Text("Couldn’t request access. Try again or review permissions in Health.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Requests only \(metric.label). Nothing is written to Apple Health.")
            }
            Section {
                Picker("History", selection: $days) {
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("365 days").tag(365)
                }
                .pickerStyle(.segmented)
                if !service.isAvailable {
                    Text("Apple Health isn’t available on this device.")
                } else if loadFailed {
                    Text("Couldn’t load readings.")
                    Button("Try Again") { reload() }
                } else if let history, scenePhase == .active {
                    if history.limited {
                        Label("Apple Health limits the history available for this period.", systemImage: "clock")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if history.readings.isEmpty {
                        Text("No readings available. Check the date range and read access in Health.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(history.readings) { reading in
                        LabeledContent {
                            Text(reading.value).monospacedDigit()
                        } label: {
                            Text(reading.date.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                } else {
                    ProgressView("Loading readings…")
                }
            } header: {
                Text("Dated readings")
            } footer: {
                if metric == .falls {
                    Text("Each row shows the count in one Apple Health record. Records can overlap, so counts are shown separately.")
                } else {
                    Text("Dates show when each measurement started. The newest reading appears first.")
                }
            }
        }
        .navigationTitle(metric.label)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: days) { reload() }
        .onChange(of: scenePhase) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in reload() }
        .task(id: refresh) {
            guard service.isAvailable, scenePhase == .active, !requesting else { return }
            do {
                let result = try await service.load(metric, in: .lastDays(days, endingOn: .now))
                if !Task.isCancelled { history = result }
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
    }

    private func reload() {
        history = nil
        loadFailed = false
        refresh = UUID()
    }
}
