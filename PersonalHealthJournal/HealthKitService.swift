import Foundation
import HealthKit
import SwiftUI

struct HealthMetricSummary: Identifiable, Equatable {
    let id: String
    let section: String
    let label: String
    let value: String?
}

struct HealthKitSnapshot: Equatable {
    let startDate: Date
    let endDate: Date
    let metrics: [HealthMetricSummary]
}

@MainActor
final class HealthKitService: ObservableObject {
    @Published private(set) var snapshot: HealthKitSnapshot?
    @Published private(set) var statusMessage = "Apple Health access has not been requested."
    @Published private(set) var isLoading = false

    private let healthStore = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    let requestedCategories = [
        "Sleep", "State of Mind", "Heart Rate", "Resting Heart Rate",
        "Heart Rate Variability", "Walking Heart Rate", "Blood Pressure",
        "Steps", "Walking / Running Distance", "Active Energy", "Exercise Time",
        "Stand Time", "Workouts", "Weight", "BMI", "Oxygen Saturation",
        "Respiratory Rate", "Time in Daylight", "Mindful Minutes", "Walking Mobility"
    ]

    func requestAccessAndLoad() async {
        guard isAvailable else {
            statusMessage = "Apple Health is not available on this device."
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            try await healthStore.requestAuthorization(toShare: [], read: dataTypes)
            await loadRecentData()
        } catch {
            snapshot = nil
            statusMessage = "Apple Health data is unavailable. You can continue using the journal normally."
        }
    }

    func loadRecentData() async {
        guard isAvailable else {
            statusMessage = "Apple Health is not available on this device."
            return
        }

        let range = StatisticsDateRange.sevenDays(endingOn: .now)
        var metrics = [HealthMetricSummary]()
        metrics.append(.init(
            id: "sleep", section: "Sleep", label: "Time Asleep",
            value: await categoryDuration(.sleepAnalysis, in: range, asleepOnly: true)
        ))
        metrics.append(.init(
            id: "stateOfMind", section: "Mental Health", label: "State of Mind",
            value: await stateOfMindValue(in: range)
        ))

        for definition in quantityDefinitions {
            let number = try? await fetchQuantity(definition, in: range)
            metrics.append(.init(
                id: definition.id,
                section: definition.section,
                label: definition.label,
                value: number.flatMap(definition.format)
            ))
        }

        metrics.append(.init(
            id: "workouts", section: "Activity", label: "Workouts",
            value: await workoutValue(in: range)
        ))
        metrics.append(.init(
            id: "mindful", section: "Other Signals", label: "Mindful Minutes",
            value: await categoryDuration(.mindfulSession, in: range, asleepOnly: false)
        ))

        snapshot = .init(startDate: range.start, endDate: range.end, metrics: metrics)
        statusMessage = "Showing available Apple Health data from the last 7 days. Missing values remain missing."
    }

    private var dataTypes: Set<HKObjectType> {
        var types = Set(quantityDefinitions.map { $0.type as HKObjectType })
        if let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { types.insert(type) }
        if let type = HKObjectType.categoryType(forIdentifier: .mindfulSession) { types.insert(type) }
        types.insert(HKObjectType.workoutType())
        if #available(iOS 18.0, *) { types.insert(HKObjectType.stateOfMindType()) }
        return types
    }

    private var quantityDefinitions: [QuantityDefinition] {
        [
            make("heartRate", "Cardiovascular", "Heart Rate", .heartRate, "count/min", .average, 1, "bpm"),
            make("restingHR", "Cardiovascular", "Resting Heart Rate", .restingHeartRate, "count/min", .average, 1, "bpm"),
            make("hrv", "Cardiovascular", "Heart Rate Variability", .heartRateVariabilitySDNN, "ms", .average, 0, "ms"),
            make("walkingHR", "Cardiovascular", "Walking Heart Rate", .walkingHeartRateAverage, "count/min", .average, 1, "bpm"),
            make("systolic", "Cardiovascular", "Systolic Blood Pressure", .bloodPressureSystolic, "mmHg", .average, 0, "mmHg"),
            make("diastolic", "Cardiovascular", "Diastolic Blood Pressure", .bloodPressureDiastolic, "mmHg", .average, 0, "mmHg"),
            make("steps", "Activity", "Steps", .stepCount, "count", .sum, 0, "steps"),
            make("distance", "Activity", "Walking / Running Distance", .distanceWalkingRunning, "mi", .sum, 2, "mi"),
            make("energy", "Activity", "Active Energy", .activeEnergyBurned, "kcal", .sum, 0, "kcal"),
            make("exercise", "Activity", "Exercise Time", .appleExerciseTime, "min", .sum, 0, "min"),
            make("stand", "Activity", "Stand Time", .appleStandTime, "min", .sum, 0, "min"),
            make("weight", "Body Measurements", "Weight", .bodyMass, "lb", .latest, 1, "lb"),
            make("bmi", "Body Measurements", "BMI", .bodyMassIndex, "count", .latest, 1, ""),
            make("oxygen", "Other Signals", "Oxygen Saturation", .oxygenSaturation, "%", .average, 1, "%"),
            make("respiratory", "Other Signals", "Respiratory Rate", .respiratoryRate, "count/min", .average, 1, "breaths/min"),
            make("daylight", "Other Signals", "Time in Daylight", .timeInDaylight, "min", .sum, 0, "min"),
            make("walkingSpeed", "Walking Mobility", "Walking Speed", .walkingSpeed, "mi/hr", .average, 2, "mph"),
            make("stepLength", "Walking Mobility", "Step Length", .walkingStepLength, "in", .average, 1, "in"),
            make("asymmetry", "Walking Mobility", "Walking Asymmetry", .walkingAsymmetryPercentage, "%", .average, 1, "%"),
            make("doubleSupport", "Walking Mobility", "Double Support Time", .walkingDoubleSupportPercentage, "%", .average, 1, "%"),
            make("stairUp", "Walking Mobility", "Stair Ascent Speed", .stairAscentSpeed, "ft/s", .average, 2, "ft/s"),
            make("stairDown", "Walking Mobility", "Stair Descent Speed", .stairDescentSpeed, "ft/s", .average, 2, "ft/s")
        ]
    }

    private func make(
        _ id: String, _ section: String, _ label: String,
        _ identifier: HKQuantityTypeIdentifier, _ unit: String,
        _ aggregation: QuantityAggregation, _ digits: Int, _ suffix: String
    ) -> QuantityDefinition {
        .init(
            id: id, section: section, label: label,
            type: HKObjectType.quantityType(forIdentifier: identifier)!,
            unit: HKUnit(from: unit), aggregation: aggregation,
            format: { value in
                let number = value.formatted(.number.precision(.fractionLength(digits)))
                return suffix.isEmpty ? number : "\(number) \(suffix)"
            }
        )
    }

    private func fetchQuantity(
        _ definition: QuantityDefinition,
        in range: StatisticsDateRange
    ) async throws -> Double? {
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        if definition.aggregation == .sum {
            return try await withCheckedThrowingContinuation { continuation in
                let query = HKStatisticsQuery(
                    quantityType: definition.type,
                    quantitySamplePredicate: predicate,
                    options: .cumulativeSum
                ) { _, statistics, error in
                    if let error { continuation.resume(throwing: error) }
                    else {
                        continuation.resume(
                            returning: statistics?.sumQuantity()?.doubleValue(for: definition.unit)
                        )
                    }
                }
                healthStore.execute(query)
            }
        }

        let samples = try await quantitySamples(definition.type, predicate: predicate)
        guard !samples.isEmpty else { return nil }
        if definition.aggregation == .latest {
            return samples.max { $0.endDate < $1.endDate }?.quantity.doubleValue(for: definition.unit)
        }
        let values = samples.map { $0.quantity.doubleValue(for: definition.unit) }
        return values.reduce(0, +) / Double(values.count)
    }

    private func quantitySamples(
        _ type: HKQuantityType,
        predicate: NSPredicate
    ) async throws -> [HKQuantitySample] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: samples as? [HKQuantitySample] ?? []) }
            }
            healthStore.execute(query)
        }
    }

    private func categoryDuration(
        _ identifier: HKCategoryTypeIdentifier,
        in range: StatisticsDateRange,
        asleepOnly: Bool
    ) async -> String? {
        guard let type = HKObjectType.categoryType(forIdentifier: identifier) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: [])
        let samples: [HKCategorySample]
        do { samples = try await categorySamples(type, predicate: predicate) }
        catch { return nil }

        let asleepValues: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue
        ]
        let intervals = samples
            .filter { !asleepOnly || asleepValues.contains($0.value) }
            .map { (max($0.startDate, range.start), min($0.endDate, range.end)) }
            .filter { $0.0 < $0.1 }
            .sorted { $0.0 < $1.0 }
        guard var current = intervals.first else { return nil }

        var duration: TimeInterval = 0
        for interval in intervals.dropFirst() {
            if interval.0 <= current.1 { current.1 = max(current.1, interval.1) }
            else {
                duration += current.1.timeIntervalSince(current.0)
                current = interval
            }
        }
        duration += current.1.timeIntervalSince(current.0)
        let minutes = Int(duration / 60)
        return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
    }

    private func categorySamples(
        _ type: HKCategoryType,
        predicate: NSPredicate
    ) async throws -> [HKCategorySample] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: samples as? [HKCategorySample] ?? []) }
            }
            healthStore.execute(query)
        }
    }

    private func workoutValue(in range: StatisticsDateRange) async -> String? {
        let predicate = HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: [])
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.workoutType(), predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                guard error == nil, let samples, !samples.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: samples.count == 1 ? "1 workout" : "\(samples.count) workouts")
            }
            healthStore.execute(query)
        }
    }

    private func stateOfMindValue(in range: StatisticsDateRange) async -> String? {
        guard #available(iOS 18.0, *) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: [])
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.stateOfMindType(), predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                guard error == nil,
                      let states = samples as? [HKStateOfMind], !states.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                let average = states.map(\.valence).reduce(0, +) / Double(states.count)
                let value = average.formatted(.number.precision(.fractionLength(2)))
                continuation.resume(returning: "\(value) average · \(states.count) entries")
            }
            healthStore.execute(query)
        }
    }
}

private enum QuantityAggregation { case sum, average, latest }

private struct QuantityDefinition {
    let id: String
    let section: String
    let label: String
    let type: HKQuantityType
    let unit: HKUnit
    let aggregation: QuantityAggregation
    let format: (Double) -> String
}

struct HealthDataView: View {
    @StateObject private var healthKit = HealthKitService()

    var body: some View {
        List {
            Section {
                ForEach(healthKit.requestedCategories, id: \.self) { category in
                    Label(category, systemImage: "checkmark.circle")
                }
                Button("Request Apple Health Access") {
                    Task { await healthKit.requestAccessAndLoad() }
                }
                .disabled(healthKit.isLoading || !healthKit.isAvailable)
            } header: {
                Text("Read Access")
            } footer: {
                Text("Access is read-only. Measurements remain in Apple Health and are not copied into the journal database.")
            }

            if healthKit.isLoading {
                Section("Recent 7 Days") { ProgressView("Loading Apple Health data…") }
            } else {
                ForEach(metricSections, id: \.self) { section in
                    Section(section) {
                        ForEach(metrics(in: section)) { metric in
                            LabeledContent(metric.label, value: metric.value ?? "No data")
                        }
                    }
                }
            }

            Section {
                Text(healthKit.statusMessage).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Apple Health")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var summaries: [HealthMetricSummary] { healthKit.snapshot?.metrics ?? [] }

    private var metricSections: [String] {
        [
            "Sleep", "Mental Health", "Cardiovascular", "Activity",
            "Body Measurements", "Other Signals", "Walking Mobility"
        ].filter { section in summaries.contains { $0.section == section } }
    }

    private func metrics(in section: String) -> [HealthMetricSummary] {
        summaries.filter { $0.section == section }
    }
}
