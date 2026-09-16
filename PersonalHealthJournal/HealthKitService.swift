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

struct HealthDataAvailability: Identifiable, Equatable {
    enum Unit: Equatable {
        case days
        case readings
    }

    let id: String
    let label: String
    let count: Int
    let unit: Unit

    var valueText: String {
        guard count > 0 else { return "No data" }
        return switch unit {
        case .days: count == 1 ? "1 day" : "\(count) days"
        case .readings: count == 1 ? "1 reading" : "\(count) readings"
        }
    }
}

struct HealthTimelineSummary: Identifiable, Equatable {
    let id: String
    let timestamp: Date
    let title: String
    let detail: String
}

struct HealthTrendMetric: Identifiable, Equatable {
    let id: String
    let section: String
    let label: String
    let currentValue: String?
    let previousValue: String?
}

struct HealthKitSymptomMapping: Equatable {
    let localName: String
    let identifier: HKCategoryTypeIdentifier

    static let supported = [
        HealthKitSymptomMapping(localName: "Headache", identifier: .headache),
        HealthKitSymptomMapping(localName: "Dizziness / Vertigo", identifier: .dizziness),
        HealthKitSymptomMapping(localName: "Fatigue", identifier: .fatigue),
        HealthKitSymptomMapping(localName: "Nausea", identifier: .nausea)
    ]

    static func mapping(forLocalName name: String, isBuiltIn: Bool) -> Self? {
        guard isBuiltIn else { return nil }
        return supported.first { $0.localName == name }
    }
}

enum HealthKitWriteResult: Equatable {
    case saved
    case alreadyExists
    case unavailable
    case notAuthorized
    case failed
}

@MainActor
final class HealthKitService: ObservableObject {
    @Published private(set) var snapshot: HealthKitSnapshot?
    @Published private(set) var availability = [HealthDataAvailability]()
    @Published private(set) var timelineSummaries = [HealthTimelineSummary]()
    @Published private(set) var trendMetrics = [HealthTrendMetric]()
    @Published private(set) var statusMessage = "Apple Health access has not been requested."
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingAvailability = false
    @Published private(set) var isLoadingTrends = false

    private let healthStore = HKHealthStore()
    private let writtenSymptomIDsKey = "writtenHealthKitSymptomEpisodeIDs"
    private let writtenStateOfMindIDsKey = "writtenHealthKitStateOfMindCheckInIDs"

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }
    var supportsStateOfMind: Bool {
        if #available(iOS 18.0, *) { return isAvailable }
        return false
    }

    let requestedCategories = [
        "Sleep", "State of Mind", "Heart Rate", "Resting Heart Rate",
        "Heart Rate Variability", "Walking Heart Rate", "Blood Pressure",
        "Steps", "Walking / Running Distance", "Active Energy", "Exercise Time",
        "Stand Time", "Workouts", "Weight", "BMI", "Oxygen Saturation",
        "Respiratory Rate", "Time in Daylight", "Mindful Minutes", "Walking Mobility"
    ]

    private var asleepValues: Set<Int> {
        [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue
        ]
    }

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

    func requestSymptomWriteAccess() async -> Bool {
        guard isAvailable else { return false }
        let symptomTypes = Set(HealthKitSymptomMapping.supported.compactMap {
            HKObjectType.categoryType(forIdentifier: $0.identifier)
        })
        guard !symptomTypes.isEmpty else { return false }

        do {
            try await healthStore.requestAuthorization(
                toShare: symptomTypes,
                read: symptomTypes
            )
            return symptomTypes.contains {
                healthStore.authorizationStatus(for: $0) == .sharingAuthorized
            }
        } catch {
            return false
        }
    }

    func requestStateOfMindWriteAccess() async -> Bool {
        guard #available(iOS 18.0, *), isAvailable else { return false }
        let type = HKObjectType.stateOfMindType()
        do {
            try await healthStore.requestAuthorization(toShare: [type], read: [type])
            return healthStore.authorizationStatus(for: type) == .sharingAuthorized
        } catch {
            return false
        }
    }

    func saveStateOfMind(
        checkInID: UUID,
        timestamp: Date,
        mood: Int
    ) async -> HealthKitWriteResult {
        guard #available(iOS 18.0, *), isAvailable else { return .unavailable }
        let type = HKObjectType.stateOfMindType()
        guard healthStore.authorizationStatus(for: type) == .sharingAuthorized else {
            return .notAuthorized
        }
        guard let valence = Self.stateOfMindValence(for: mood) else { return .failed }

        let externalID = checkInID.uuidString
        if writtenStateOfMindIDs.contains(externalID) {
            return .alreadyExists
        }
        if await sampleExists(type: type, externalID: externalID) {
            return .alreadyExists
        }

        let sample = HKStateOfMind(
            date: timestamp,
            kind: .dailyMood,
            valence: valence,
            labels: [],
            associations: [],
            metadata: [
                HKMetadataKeyExternalUUID: externalID,
                HKMetadataKeyWasUserEntered: true
            ]
        )
        do {
            try await healthStore.save(sample)
            recordWrittenStateOfMindID(externalID)
            return .saved
        } catch {
            return .failed
        }
    }

    static func stateOfMindValence(for mood: Int) -> Double? {
        switch mood {
        case 1: -1
        case 2: -0.5
        case 3: 0
        case 4: 0.5
        case 5: 1
        default: nil
        }
    }

    func saveSymptom(
        episodeID: UUID,
        timestamp: Date,
        severity: Int,
        mapping: HealthKitSymptomMapping
    ) async -> HealthKitWriteResult {
        guard isAvailable,
              HealthKitSymptomMapping.supported.contains(mapping),
              let symptomType = HKObjectType.categoryType(forIdentifier: mapping.identifier) else {
            return .unavailable
        }
        guard healthStore.authorizationStatus(for: symptomType) == .sharingAuthorized else {
            return .notAuthorized
        }
        guard let healthKitSeverity = Self.symptomSeverityValue(for: severity) else {
            return .failed
        }

        let externalID = episodeID.uuidString
        if writtenSymptomIDs.contains(externalID) {
            return .alreadyExists
        }
        if await sampleExists(type: symptomType, externalID: externalID) {
            return .alreadyExists
        }

        let sample = HKCategorySample(
            type: symptomType,
            value: healthKitSeverity,
            start: timestamp,
            end: timestamp,
            metadata: [
                HKMetadataKeyExternalUUID: externalID,
                HKMetadataKeyWasUserEntered: true
            ]
        )

        do {
            try await healthStore.save(sample)
            recordWrittenSymptomID(externalID)
            return .saved
        } catch {
            return .failed
        }
    }

    static func symptomSeverityValue(for severity: Int) -> Int? {
        switch severity {
        case 1: HKCategoryValueSeverity.mild.rawValue
        case 2: HKCategoryValueSeverity.moderate.rawValue
        case 3: HKCategoryValueSeverity.severe.rawValue
        default: nil
        }
    }

    private func sampleExists(
        type: HKSampleType,
        externalID: String
    ) async -> Bool {
        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            allowedValues: [externalID]
        )
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                continuation.resume(returning: error == nil && !(samples?.isEmpty ?? true))
            }
            healthStore.execute(query)
        }
    }

    private var writtenSymptomIDs: Set<String> {
        let current = UserDefaults.standard.stringArray(forKey: writtenSymptomIDsKey) ?? []
        let phase22Headaches = UserDefaults.standard.stringArray(
            forKey: "writtenHeadacheEpisodeIDs"
        ) ?? []
        return Set(current + phase22Headaches)
    }

    private func recordWrittenSymptomID(_ id: String) {
        var ids = writtenSymptomIDs
        ids.insert(id)
        UserDefaults.standard.set(Array(ids).sorted(), forKey: writtenSymptomIDsKey)
    }

    private var writtenStateOfMindIDs: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: writtenStateOfMindIDsKey) ?? [])
    }

    private func recordWrittenStateOfMindID(_ id: String) {
        var ids = writtenStateOfMindIDs
        ids.insert(id)
        UserDefaults.standard.set(Array(ids).sorted(), forKey: writtenStateOfMindIDsKey)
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

    func reportSnapshot(in range: StatisticsDateRange) async -> HealthKitSnapshot? {
        guard isAvailable else { return nil }
        var metrics = [
            HealthMetricSummary(
                id: "sleep",
                section: "Sleep",
                label: "Average Sleep",
                value: await sleepAverageMinutes(in: range).map(durationText)
            ),
            HealthMetricSummary(
                id: "stateOfMind",
                section: "Mental Health",
                label: "State of Mind",
                value: await stateOfMindValue(in: range)
            )
        ]
        metrics.append(HealthMetricSummary(
            id: "steps",
            section: "Activity",
            label: "Average Daily Steps",
            value: await dailyQuantityAverage(.stepCount, unit: .count(), in: range).map {
                $0.formatted(.number.precision(.fractionLength(0)))
            }
        ))
        metrics.append(HealthMetricSummary(
            id: "exercise",
            section: "Activity",
            label: "Average Daily Exercise",
            value: await dailyQuantityAverage(.appleExerciseTime, unit: .minute(), in: range).map(durationText)
        ))
        metrics.append(await reportQuantitySummary(id: "restingHR", in: range))
        metrics.append(await reportQuantitySummary(id: "hrv", in: range))
        metrics.append(await reportQuantitySummary(id: "weight", in: range))
        return HealthKitSnapshot(startDate: range.start, endDate: range.end, metrics: metrics)
    }

    private func reportQuantitySummary(
        id: String,
        in range: StatisticsDateRange
    ) async -> HealthMetricSummary {
        guard let definition = quantityDefinitions.first(where: { $0.id == id }) else {
            return HealthMetricSummary(id: id, section: "Other", label: id, value: nil)
        }
        let number = try? await fetchQuantity(definition, in: range)
        return HealthMetricSummary(
            id: definition.id,
            section: definition.section,
            label: definition.label,
            value: number.flatMap { $0 }.map(definition.format)
        )
    }

    func loadAvailability(in range: StatisticsDateRange) async {
        guard isAvailable else {
            availability = []
            return
        }

        isLoadingAvailability = true
        defer { isLoadingAvailability = false }

        var results = [HealthDataAvailability]()
        results.append(await dayAvailability(
            id: "sleepDays", label: "Sleep", category: .sleepAnalysis,
            in: range, asleepOnly: true
        ))
        results.append(await quantityAvailability(
            id: "heartRateDays", label: "Heart Rate", identifier: .heartRate,
            unit: .days, in: range
        ))
        results.append(await quantityAvailability(
            id: "hrvDays", label: "Heart Rate Variability",
            identifier: .heartRateVariabilitySDNN, unit: .days, in: range
        ))
        results.append(await stateOfMindAvailability(in: range))
        results.append(await quantityAvailability(
            id: "bloodPressureReadings", label: "Blood Pressure",
            identifier: .bloodPressureSystolic, unit: .readings, in: range
        ))
        results.append(await quantityAvailability(
            id: "stepDays", label: "Steps", identifier: .stepCount,
            unit: .days, in: range
        ))
        results.append(await quantityAvailability(
            id: "weightReadings", label: "Weight", identifier: .bodyMass,
            unit: .readings, in: range
        ))
        results.append(await quantityAvailability(
            id: "oxygenReadings", label: "Oxygen Saturation",
            identifier: .oxygenSaturation, unit: .readings, in: range
        ))
        availability = results
    }

    func loadTimeline(for date: Date) async {
        guard isAvailable else {
            timelineSummaries = []
            return
        }

        let calendar = Calendar.autoupdatingCurrent
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let range = StatisticsDateRange(start: start, end: end)
        let sleepRange = Self.sleepDayRange(endingOn: date, calendar: calendar)
        var summaries = [HealthTimelineSummary]()

        if let sleep = await sleepTimelineSummary(in: sleepRange) { summaries.append(sleep) }
        if let stateOfMind = await stateOfMindTimelineSummary(in: range) {
            summaries.append(stateOfMind)
        }
        if let bloodPressure = await bloodPressureTimelineSummary(in: range) {
            summaries.append(bloodPressure)
        }
        if let weight = await latestQuantityTimelineSummary(
            id: "weight", title: "Weight", identifier: .bodyMass,
            unit: HKUnit.pound(), digits: 1, suffix: "lb", in: range
        ) { summaries.append(weight) }

        timelineSummaries = summaries.sorted { $0.timestamp > $1.timestamp }
    }

    /// Apple Health assigns an overnight sleep session to the day on which the
    /// person wakes. A midnight-to-midnight query drops the part before midnight,
    /// so use an evening-to-evening window for the Home screen's daily summary.
    static func sleepDayRange(
        endingOn date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> StatisticsDateRange {
        let dayStart = calendar.startOfDay(for: date)
        let previousDay = calendar.date(byAdding: .day, value: -1, to: dayStart)!
        let start = calendar.date(byAdding: .hour, value: 18, to: previousDay)!
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return StatisticsDateRange(start: start, end: end)
    }

    func loadTrends(in range: StatisticsDateRange) async {
        guard isAvailable else {
            trendMetrics = []
            return
        }

        isLoadingTrends = true
        defer { isLoadingTrends = false }
        let previous = range.previousPeriod

        trendMetrics = [
            await trendMetric(
                id: "sleep", section: "Sleep", label: "Average Sleep",
                current: await sleepAverageMinutes(in: range),
                previous: await sleepAverageMinutes(in: previous),
                format: durationText
            ),
            await trendMetric(
                id: "steps", section: "Activity", label: "Average Daily Steps",
                current: await dailyQuantityAverage(.stepCount, unit: .count(), in: range),
                previous: await dailyQuantityAverage(.stepCount, unit: .count(), in: previous),
                format: { $0.formatted(.number.precision(.fractionLength(0))) }
            ),
            await quantityTrendMetric(
                id: "restingHR", section: "Cardiovascular", label: "Resting Heart Rate",
                identifier: .restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()),
                suffix: "bpm", digits: 1, in: range
            ),
            await quantityTrendMetric(
                id: "hrv", section: "Cardiovascular", label: "Heart Rate Variability",
                identifier: .heartRateVariabilitySDNN, unit: .secondUnit(with: .milli),
                suffix: "ms", digits: 0, in: range
            ),
            await quantityTrendMetric(
                id: "weight", section: "Body Measurements", label: "Average Weight",
                identifier: .bodyMass, unit: .pound(), suffix: "lb", digits: 1, in: range
            )
        ]
    }

    private func sleepTimelineSummary(
        in range: StatisticsDateRange
    ) async -> HealthTimelineSummary? {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        guard let samples = try? await categorySamples(type, predicate: predicate) else { return nil }
        let asleep = samples.filter { asleepValues.contains($0.value) }
        guard let timestamp = asleep.map(\.endDate).max() else { return nil }
        let stageDurations = Dictionary(grouping: asleep, by: \.value).values.map { stage in
            stage.reduce(0.0) { duration, sample in
                duration + min(sample.endDate, range.end)
                    .timeIntervalSince(max(sample.startDate, range.start))
            }
        }
        let minutes = Self.appleHealthDailySleepMinutes(stageDurations: stageDurations)
        guard minutes > 0 else { return nil }
        let value = durationText(Double(minutes))
        return .init(id: "health-sleep", timestamp: timestamp, title: "Sleep", detail: value)
    }

    /// Apple Health rounds each asleep stage up to a whole minute before adding
    /// the stages for its daily headline total.
    static func appleHealthDailySleepMinutes(stageDurations: [TimeInterval]) -> Int {
        stageDurations.reduce(0) { total, duration in
            total + Int(ceil(duration / 60))
        }
    }

    private func stateOfMindTimelineSummary(
        in range: StatisticsDateRange
    ) async -> HealthTimelineSummary? {
        guard #available(iOS 18.0, *) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        let states: [HKStateOfMind] = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.stateOfMindType(), predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                continuation.resume(returning: error == nil ? samples as? [HKStateOfMind] ?? [] : [])
            }
            healthStore.execute(query)
        }
        guard let timestamp = states.map(\.startDate).max(), !states.isEmpty else { return nil }
        let average = states.map(\.valence).reduce(0, +) / Double(states.count)
        let detail = "Average valence \(average.formatted(.number.precision(.fractionLength(2)))) · \(states.count) entries"
        return .init(id: "health-state-of-mind", timestamp: timestamp, title: "State of Mind", detail: detail)
    }

    private func bloodPressureTimelineSummary(
        in range: StatisticsDateRange
    ) async -> HealthTimelineSummary? {
        guard let systolicType = HKObjectType.quantityType(forIdentifier: .bloodPressureSystolic),
              let diastolicType = HKObjectType.quantityType(forIdentifier: .bloodPressureDiastolic) else {
            return nil
        }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        let systolic = (try? await quantitySamples(systolicType, predicate: predicate))?
            .max { $0.endDate < $1.endDate }
        let diastolic = (try? await quantitySamples(diastolicType, predicate: predicate))?
            .max { $0.endDate < $1.endDate }
        guard let systolic, let diastolic else { return nil }
        let unit = HKUnit.millimeterOfMercury()
        let top = systolic.quantity.doubleValue(for: unit).formatted(.number.precision(.fractionLength(0)))
        let bottom = diastolic.quantity.doubleValue(for: unit).formatted(.number.precision(.fractionLength(0)))
        return .init(
            id: "health-blood-pressure", timestamp: max(systolic.endDate, diastolic.endDate),
            title: "Blood Pressure", detail: "\(top)/\(bottom) mmHg"
        )
    }

    private func latestQuantityTimelineSummary(
        id: String,
        title: String,
        identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        digits: Int,
        suffix: String,
        in range: StatisticsDateRange
    ) async -> HealthTimelineSummary? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        guard let sample = (try? await quantitySamples(type, predicate: predicate))?
            .max(by: { $0.endDate < $1.endDate }) else { return nil }
        let value = sample.quantity.doubleValue(for: unit)
            .formatted(.number.precision(.fractionLength(digits)))
        return .init(id: "health-\(id)", timestamp: sample.endDate, title: title, detail: "\(value) \(suffix)")
    }

    private func sleepAverageMinutes(in range: StatisticsDateRange) async -> Double? {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        guard let samples = try? await categorySamples(type, predicate: predicate) else { return nil }
        let asleep = samples.filter { asleepValues.contains($0.value) }
        let days = uniqueDayCount(asleep.map(\.startDate), in: range)
        guard days > 0 else { return nil }
        let minutes = asleep.reduce(0.0) { total, sample in
            total + min(sample.endDate, range.end).timeIntervalSince(max(sample.startDate, range.start)) / 60
        }
        return minutes / Double(days)
    }

    private func dailyQuantityAverage(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        in range: StatisticsDateRange
    ) async -> Double? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        guard let samples = try? await quantitySamples(type, predicate: predicate), !samples.isEmpty else {
            return nil
        }
        let calendar = Calendar.autoupdatingCurrent
        let totals = Dictionary(grouping: samples) { calendar.startOfDay(for: $0.startDate) }
            .mapValues { $0.reduce(0) { $0 + $1.quantity.doubleValue(for: unit) } }
        return totals.values.reduce(0, +) / Double(totals.count)
    }

    private func quantityTrendMetric(
        id: String,
        section: String,
        label: String,
        identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        suffix: String,
        digits: Int,
        in range: StatisticsDateRange
    ) async -> HealthTrendMetric {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else {
            return .init(id: id, section: section, label: label, currentValue: nil, previousValue: nil)
        }
        let definition = QuantityDefinition(
            id: id, section: section, label: label, type: type, unit: unit,
            aggregation: .average, format: { _ in "" }
        )
        let current = try? await fetchQuantity(definition, in: range)
        let previous = try? await fetchQuantity(definition, in: range.previousPeriod)
        let format: (Double) -> String = {
            let number = $0.formatted(.number.precision(.fractionLength(digits)))
            return "\(number) \(suffix)"
        }
        return .init(
            id: id, section: section, label: label,
            currentValue: current.flatMap { $0 }.map(format),
            previousValue: previous.flatMap { $0 }.map(format)
        )
    }

    private func trendMetric(
        id: String,
        section: String,
        label: String,
        current: Double?,
        previous: Double?,
        format: (Double) -> String
    ) async -> HealthTrendMetric {
        .init(
            id: id, section: section, label: label,
            currentValue: current.map(format), previousValue: previous.map(format)
        )
    }

    private func durationText(_ minutes: Double) -> String {
        let rounded = Int(minutes.rounded())
        return rounded >= 60 ? "\(rounded / 60) hr \(rounded % 60) min" : "\(rounded) min"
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
                let displayValue = Self.displayValue(value, healthKitUnit: unit)
                let number = displayValue.formatted(.number.precision(.fractionLength(digits)))
                return suffix.isEmpty ? number : "\(number) \(suffix)"
            }
        )
    }

    nonisolated static func displayValue(_ value: Double, healthKitUnit: String) -> Double {
        // HealthKit represents percentages as fractions from 0.0 through 1.0.
        healthKitUnit == "%" ? value * 100 : value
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

    private func quantityAvailability(
        id: String,
        label: String,
        identifier: HKQuantityTypeIdentifier,
        unit: HealthDataAvailability.Unit,
        in range: StatisticsDateRange
    ) async -> HealthDataAvailability {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else {
            return .init(id: id, label: label, count: 0, unit: unit)
        }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        let samples = (try? await quantitySamples(type, predicate: predicate)) ?? []
        let count: Int
        switch unit {
        case .days:
            count = uniqueDayCount(samples.map(\.startDate), in: range)
        case .readings:
            count = samples.count
        }
        return .init(id: id, label: label, count: count, unit: unit)
    }

    private func dayAvailability(
        id: String,
        label: String,
        category: HKCategoryTypeIdentifier,
        in range: StatisticsDateRange,
        asleepOnly: Bool
    ) async -> HealthDataAvailability {
        guard let type = HKObjectType.categoryType(forIdentifier: category) else {
            return .init(id: id, label: label, count: 0, unit: .days)
        }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        var samples = (try? await categorySamples(type, predicate: predicate)) ?? []
        if asleepOnly {
            samples = samples.filter { asleepValues.contains($0.value) }
        }
        return .init(
            id: id,
            label: label,
            count: uniqueDayCount(samples.map(\.startDate), in: range),
            unit: .days
        )
    }

    private func stateOfMindAvailability(
        in range: StatisticsDateRange
    ) async -> HealthDataAvailability {
        guard #available(iOS 18.0, *) else {
            return .init(id: "stateOfMindDays", label: "State of Mind", count: 0, unit: .days)
        }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: []
        )
        let dates: [Date] = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.stateOfMindType(), predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: nil
            ) { _, samples, error in
                continuation.resume(returning: error == nil ? samples?.map(\.startDate) ?? [] : [])
            }
            healthStore.execute(query)
        }
        return .init(
            id: "stateOfMindDays", label: "State of Mind",
            count: uniqueDayCount(dates, in: range), unit: .days
        )
    }

    private func uniqueDayCount(
        _ dates: [Date],
        in range: StatisticsDateRange
    ) -> Int {
        StatisticsEngine.symptomDayCount(timestamps: dates, in: range)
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
    @State private var showingCategories = false

    var body: some View {
        List {
            Section {
                Button("Request Apple Health Access") {
                    Task { await healthKit.requestAccessAndLoad() }
                }
                .disabled(healthKit.isLoading || !healthKit.isAvailable)

                DisclosureGroup("Requested Categories", isExpanded: $showingCategories) {
                    ForEach(healthKit.requestedCategories, id: \.self) { category in
                        Label(category, systemImage: "checkmark.circle")
                    }
                }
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
