import Foundation
import HealthKit
import SwiftUI

/// A missing key says nothing about whether the user granted access.
/// Keep the bounds local to a single refresh, since permissions can change.
struct HealthHistory {
    let bounds: [HKObjectType: Date]

    static func load(
        _ lookup: () async throws -> [HKObjectType: Date]
    ) async -> HealthHistory? {
        do { return HealthHistory(bounds: try await lookup()) }
        catch { return nil }
    }

    static func window(for range: StatisticsDateRange, earliest: Date?) -> StatisticsDateRange? {
        let start = max(range.start, earliest ?? range.start)
        guard start < range.end else { return nil }
        return StatisticsDateRange(start: start, end: range.end)
    }

    // Don't treat an authorization cutoff partway through a night or day
    // as evidence of shorter sleep or lower activity.
    static func completeDays(
        for range: StatisticsDateRange, earliest: Date?, calendar: Calendar = .autoupdatingCurrent
    ) -> StatisticsDateRange? {
        guard let clipped = window(for: range, earliest: earliest) else { return nil }
        guard clipped != range else { return range }
        if range.start == calendar.startOfDay(for: range.start) {
            guard let day = calendar.dateInterval(of: .day, for: clipped.start) else { return nil }
            return clipped.start == day.start ? clipped : window(for: range, earliest: day.end)
        }
        let boundary = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: range.start)
        if calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: clipped.start) == boundary {
            return clipped
        }
        guard let next = calendar.nextDate(
            after: clipped.start, matching: boundary, matchingPolicy: .nextTime
        ) else { return nil }
        return window(for: range, earliest: next)
    }

    static func annotate(_ value: String?, limited: Bool) -> String? {
        value.map { limited ? $0 + " (partial history)" : $0 }
    }

    @MainActor
    func value(
        for type: HKObjectType, in range: StatisticsDateRange, daily: Bool = false,
        read: (StatisticsDateRange) async -> String?
    ) async -> String? {
        let earliest = bounds[type]
        let allowed = daily ? Self.completeDays(for: range, earliest: earliest)
                            : Self.window(for: range, earliest: earliest)
        guard let allowed else { return nil }
        return Self.annotate(await read(allowed), limited: allowed != range)
    }
}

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
    var limited = false

    var valueText: String {
        guard count > 0 else { return limited ? "No data (limited history)" : "No data" }
        let text = switch unit {
        case .days: count == 1 ? "1 day" : "\(count) days"
        case .readings: count == 1 ? "1 reading" : "\(count) readings"
        }
        return limited ? text + " (partial history)" : text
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

enum HealthComparisonMetric: String, CaseIterable, Identifiable {
    case sleep, steps, exercise, restingHeartRate, hrv, walkingSpeed, walkingSteadiness

    var id: Self { self }

    var title: String {
        switch self {
        case .sleep: "Prior-Night Sleep"
        case .steps: "Steps"
        case .exercise: "Exercise Time"
        case .restingHeartRate: "Resting Heart Rate"
        case .hrv: "Heart Rate Variability"
        case .walkingSpeed: "Walking Speed"
        case .walkingSteadiness: "Walking Steadiness"
        }
    }

    fileprivate var quantityType: HKQuantityType? {
        switch self {
        case .sleep: nil
        case .steps: HKQuantityType(.stepCount)
        case .exercise: HKQuantityType(.appleExerciseTime)
        case .restingHeartRate: HKQuantityType(.restingHeartRate)
        case .hrv: HKQuantityType(.heartRateVariabilitySDNN)
        case .walkingSpeed: HKQuantityType(.walkingSpeed)
        case .walkingSteadiness: HKQuantityType(.appleWalkingSteadiness)
        }
    }

    fileprivate var unit: HKUnit {
        switch self {
        case .sleep, .exercise: .minute()
        case .steps: .count()
        case .restingHeartRate: HKUnit.count().unitDivided(by: .minute())
        case .hrv: .secondUnit(with: .milli)
        case .walkingSpeed: HKUnit.mile().unitDivided(by: .hour())
        case .walkingSteadiness: .percent()
        }
    }

    fileprivate var usesDailyTotal: Bool { self == .steps || self == .exercise }

    func format(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "Unavailable" }
        let number = value.formatted(.number.precision(.fractionLength(0...1)))
        switch self {
        case .sleep:
            if value < Double(Int.max) { return durationText(value) }
            return number + " min"
        case .steps: return number + " steps"
        case .exercise: return number + " min"
        case .restingHeartRate: return number + " bpm"
        case .hrv: return number + " ms"
        case .walkingSpeed: return number + " mph"
        case .walkingSteadiness: return number + "%"
        }
    }
}

struct HealthComparisonSeries {
    /// Each key is the start of a local calendar day.
    let values: [Date: Double]
    let limited: Bool

    struct QuantityReading {
        let quantity: HKQuantity
        let interval: DateInterval
    }

    static func window(
        for metric: HealthComparisonMetric, in range: StatisticsDateRange, earliest: Date?,
        calendar: Calendar = .autoupdatingCurrent
    ) -> StatisticsDateRange? {
        if metric == .sleep {
            let sleep = SleepHistory.window(for: range, calendar: calendar)
            return HealthHistory.completeDays(for: sleep, earliest: earliest, calendar: calendar)
        }
        guard let clipped = HealthHistory.window(for: range, earliest: earliest) else { return nil }
        if clipped == range { return range }
        let day = calendar.startOfDay(for: clipped.start)
        if day == clipped.start { return clipped }
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
        return HealthHistory.window(for: range, earliest: calendar.startOfDay(for: nextDay))
    }

    static func dailyAverages(
        samples: [HKQuantitySample], seriesReadings: [QuantityReading] = [],
        metric: HealthComparisonMetric, in range: StatisticsDateRange,
        earliest: Date? = nil, calendar: Calendar = .autoupdatingCurrent
    ) -> [Date: Double] {
        guard let type = metric.quantityType, !metric.usesDailyTotal else { return [:] }
        let unit = metric.unit
        var byDay: [Date: (sum: Double, count: Int)] = [:]
        let singleReadings = samples.compactMap { sample -> QuantityReading? in
            guard sample.quantityType == type, sample.count == 1 else { return nil }
            return QuantityReading(quantity: sample.quantity, interval: DateInterval(start: sample.startDate, end: sample.endDate))
        }
        // A multi-day estimate belongs to its completion date only. Do not
        // carry it forward or attribute it to days before it was available.
        for reading in singleReadings + seriesReadings where range.contains(reading.interval.end) {
            if let earliest, reading.interval.start < earliest { continue }
            guard reading.quantity.is(compatibleWith: unit) else { continue }
            let raw = reading.quantity.doubleValue(for: unit)
            guard raw.isFinite, raw >= 0, metric != .restingHeartRate || raw > 0 else { continue }
            let value = metric == .walkingSteadiness ? HealthKitService.displayValue(raw, healthKitUnit: "%") : raw
            let day = calendar.startOfDay(for: reading.interval.end)
            byDay[day, default: (0, 0)].sum += value
            byDay[day, default: (0, 0)].count += 1
        }
        return byDay.compactMapValues { data in
            let average = data.sum / Double(data.count)
            return average.isFinite ? average : nil
        }
    }

    static func priorNightSleep(
        samples: [HKCategorySample], in window: StatisticsDateRange,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [Date: Double] {
        sleepValues(samples: samples, in: window, priorNightOnly: true, calendar: calendar)
    }

    static func sleepValues(
        samples: [HKCategorySample], in window: StatisticsDateRange,
        priorNightOnly: Bool, calendar: Calendar = .autoupdatingCurrent
    ) -> [Date: Double] {
        SleepHistory(samples: samples, window: window, calendar: calendar, untilNoon: priorNightOnly)
            .dailyMinutes.mapValues(Double.init)
    }
}

enum HealthComparisonError: LocalizedError {
    case unavailable

    var errorDescription: String? { "Apple Health is unavailable on this device." }
}

struct WeeklyHealth {
    struct Day: Identifiable {
        let date: Date
        let value: String

        var id: Date { date }
    }

    struct Metric: Identifiable {
        let id: String
        let label: String
        let value: String
        let limited: Bool
        let days: [Day]
    }

    struct DatedHeartRate {
        let date: Date
        let beatsPerMinute: Double
    }

    let metrics: [Metric]

    static func summarize(
        sleep: SleepHistory?,
        restingHeartRate: [DatedHeartRate],
        sleepLimited: Bool,
        restingHeartRateLimited: Bool,
        calendar: Calendar = .autoupdatingCurrent
    ) -> WeeklyHealth {
        var metrics: [Metric] = []
        if let sleep, let mean = sleep.averageMinutes {
            let days = sleep.dailyMinutes.sorted { $0.key < $1.key }.map { date, minutes in
                Day(date: date, value: durationText(Double(minutes)))
            }
            metrics.append(.init(
                id: "sleep", label: "Average Sleep", value: durationText(mean),
                limited: sleepLimited, days: days
            ))
        }

        let readings = restingHeartRate.filter { $0.beatsPerMinute.isFinite && $0.beatsPerMinute > 0 }
        let byDay = Dictionary(grouping: readings) { calendar.startOfDay(for: $0.date) }
        // Each observed day contributes equally to the week's average.
        let averages = byDay.mapValues { readings in
            readings.reduce(0) { $0 + $1.beatsPerMinute } / Double(readings.count)
        }
        if !averages.isEmpty {
            let mean = averages.values.reduce(0, +) / Double(averages.count)
            let days = averages.sorted { $0.key < $1.key }.map { date, average in
                Day(date: date, value: heartRateText(average))
            }
            metrics.append(.init(
                id: "restingHR", label: "Average Resting Heart Rate", value: heartRateText(mean),
                limited: restingHeartRateLimited, days: days
            ))
        }
        return WeeklyHealth(metrics: metrics)
    }

    private static func heartRateText(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(1)))) bpm"
    }
}

private func durationText(_ minutes: Double) -> String {
    let rounded = Int(minutes.rounded())
    return rounded >= 60 ? "\(rounded / 60) hr \(rounded % 60) min" : "\(rounded) min"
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
    @Published private(set) var historyUnavailable = false
    let historyWarning = "Couldn’t check Apple Health history limits. Try again later."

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

    private func historyLimits(for types: Set<HKObjectType>? = nil) async -> HealthHistory? {
        if #available(iOS 27.0, *) {
            let history = await HealthHistory.load {
                try await healthStore.earliestAuthorizedSampleDate(for: types ?? dataTypes)
            }
            if !Task.isCancelled { historyUnavailable = history == nil }
            return history
        }
        return HealthHistory(bounds: [:])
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
        guard let history = await historyLimits() else {
            snapshot = nil
            statusMessage = historyWarning
            return
        }
        var metrics = [HealthMetricSummary]()
        metrics.append(.init(
            id: "sleep", section: "Sleep", label: "Time Asleep",
            value: await sleepValue(in: range, history: history, average: false)
        ))
        metrics.append(.init(
            id: "stateOfMind", section: "Mental Health", label: "State of Mind",
            value: await stateOfMindValue(in: range, history: history)
        ))

        for definition in quantityDefinitions {
            metrics.append(.init(
                id: definition.id,
                section: definition.section,
                label: definition.label,
                value: await quantityValue(definition, in: range, history: history)
            ))
        }

        metrics.append(.init(
            id: "workouts", section: "Activity", label: "Workouts",
            value: await history.value(for: HKObjectType.workoutType(), in: range) { await workoutValue(in: $0) }
        ))
        metrics.append(.init(
            id: "mindful", section: "Other Signals", label: "Mindful Minutes",
            value: await mindfulDuration(in: range, history: history)
        ))

        snapshot = .init(startDate: range.start, endDate: range.end, metrics: metrics)
        statusMessage = "Showing available Apple Health data from the last 7 days. Missing values remain missing."
    }

    private func sleepMetric(in range: StatisticsDateRange, history: HealthHistory) async -> HealthMetricSummary {
        HealthMetricSummary(
            id: "sleep", section: "Sleep", label: "Average Sleep",
            value: await sleepValue(in: range, history: history, average: true)
        )
    }

    func sleepSnapshot(in range: StatisticsDateRange) async -> HealthKitSnapshot? {
        guard isAvailable, let history = await historyLimits() else { return nil }
        let metric = await sleepMetric(in: range, history: history)
        return HealthKitSnapshot(startDate: range.start, endDate: range.end, metrics: [metric])
    }

    func reportSnapshot(in range: StatisticsDateRange) async -> HealthKitSnapshot? {
        guard isAvailable, let history = await historyLimits() else { return nil }
        var metrics = [
            await sleepMetric(in: range, history: history),
            HealthMetricSummary(
                id: "stateOfMind",
                section: "Mental Health",
                label: "State of Mind",
                value: await stateOfMindValue(in: range, history: history)
            )
        ]
        metrics.append(HealthMetricSummary(
            id: "steps",
            section: "Activity",
            label: "Average Daily Steps",
            value: await stepAverage(in: range, history: history)
        ))
        metrics.append(HealthMetricSummary(
            id: "exercise",
            section: "Activity",
            label: "Average Daily Exercise",
            value: await dailyQuantityAverage(.appleExerciseTime, unit: .minute(), in: range, history: history, format: durationText)
        ))
        metrics.append(await reportQuantitySummary(id: "restingHR", in: range, history: history))
        metrics.append(await reportQuantitySummary(id: "hrv", in: range, history: history))
        metrics.append(await reportQuantitySummary(id: "weight", in: range, history: history))
        return HealthKitSnapshot(startDate: range.start, endDate: range.end, metrics: metrics)
    }

    private func reportQuantitySummary(
        id: String,
        in range: StatisticsDateRange, history: HealthHistory
    ) async -> HealthMetricSummary {
        guard let definition = quantityDefinitions.first(where: { $0.id == id }) else {
            return HealthMetricSummary(id: id, section: "Other", label: id, value: nil)
        }
        return HealthMetricSummary(
            id: definition.id,
            section: definition.section,
            label: definition.label,
            value: await quantityValue(definition, in: range, history: history)
        )
    }

    func loadAvailability(in range: StatisticsDateRange) async {
        guard isAvailable else {
            availability = []
            return
        }

        isLoadingAvailability = true
        defer { if !Task.isCancelled { isLoadingAvailability = false } }

        guard let history = await historyLimits() else {
            if !Task.isCancelled { availability = [] }
            return
        }
        let sleep = await sleepData(in: range, history: history)
        let sleepStart = SleepHistory.window(for: range).start
        let sleepLimited = history.bounds[HKCategoryType(.sleepAnalysis)].map { $0 > sleepStart } ?? false
        var results = [HealthDataAvailability(
            id: "sleepDays", label: "Sleep", count: sleep?.summary.dayCount ?? 0, unit: .days, limited: sleepLimited
        )]
        results.append(await quantityAvailability(
            id: "heartRateDays", label: "Heart Rate", identifier: .heartRate,
            unit: .days, in: range, history: history
        ))
        results.append(await quantityAvailability(
            id: "hrvDays", label: "Heart Rate Variability",
            identifier: .heartRateVariabilitySDNN, unit: .days, in: range, history: history
        ))
        results.append(await stateOfMindAvailability(in: range, history: history))
        results.append(await quantityAvailability(
            id: "bloodPressureReadings", label: "Blood Pressure",
            identifier: .bloodPressureSystolic, unit: .readings, in: range, history: history
        ))
        results.append(await quantityAvailability(
            id: "stepDays", label: "Steps", identifier: .stepCount,
            unit: .days, in: range, history: history
        ))
        results.append(await quantityAvailability(
            id: "weightReadings", label: "Weight", identifier: .bodyMass,
            unit: .readings, in: range, history: history
        ))
        results.append(await quantityAvailability(
            id: "oxygenReadings", label: "Oxygen Saturation",
            identifier: .oxygenSaturation, unit: .readings, in: range, history: history
        ))
        if !Task.isCancelled { availability = results }
    }

    func loadTimeline(for date: Date) async {
        guard isAvailable else {
            timelineSummaries = []
            return
        }

        let calendar = Calendar.autoupdatingCurrent
        let start = calendar.startOfDay(for: date)
        let end = calendar.dateInterval(of: .day, for: date)!.end
        let range = StatisticsDateRange(start: start, end: end)
        guard let history = await historyLimits() else {
            if !Task.isCancelled { timelineSummaries = [] }
            return
        }
        var summaries = [HealthTimelineSummary]()

        if let sleep = await sleepData(in: range, history: history), let timestamp = sleep.summary.lastEnd {
            let value = durationText(Double(sleep.summary.totalMinutes))
            summaries.append(.init(id: "health-sleep", timestamp: timestamp, title: "Sleep", detail: value))
        }
        if #available(iOS 18.0, *),
           let allowed = HealthHistory.window(for: range, earliest: history.bounds[HKObjectType.stateOfMindType()]),
           let stateOfMind = await stateOfMindTimelineSummary(in: allowed) {
            summaries.append(stateOfMind)
        }
        if let bloodPressure = await bloodPressureTimelineSummary(in: range, history: history) {
            summaries.append(bloodPressure)
        }
        if let weight = await latestQuantityTimelineSummary(
            id: "weight", title: "Weight", identifier: .bodyMass,
            unit: HKUnit.pound(), digits: 1, suffix: "lb", in: range, history: history
        ) { summaries.append(weight) }

        if !Task.isCancelled { timelineSummaries = summaries.sorted { $0.timestamp > $1.timestamp } }
    }

    /// Apple Health assigns an overnight sleep session to the day on which the
    /// person wakes. A midnight-to-midnight query drops the part before midnight,
    /// so use an evening-to-evening window for the Home screen's daily summary.
    static func sleepDayRange(
        endingOn date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> StatisticsDateRange {
        SleepHistory.window(for: .lastDays(1, endingOn: date, calendar: calendar), calendar: calendar)
    }

    static func appleHealthDailySleepMinutes(stageDurations: [TimeInterval]) -> Int {
        SleepHistory.roundedMinutes(stageDurations: stageDurations)
    }

    func loadTrends(in range: StatisticsDateRange) async {
        guard isAvailable else {
            trendMetrics = []
            return
        }
        isLoadingTrends = true
        defer { if !Task.isCancelled { isLoadingTrends = false } }
        guard let history = await historyLimits() else {
            if !Task.isCancelled { trendMetrics = [] }
            return
        }
        let previous = range.previousPeriod
        var results = [
            HealthTrendMetric(
                id: "sleep", section: "Sleep", label: "Average Sleep",
                currentValue: await sleepValue(in: range, history: history, average: true),
                previousValue: await sleepValue(in: previous, history: history, average: true)
            ),
            HealthTrendMetric(
                id: "steps", section: "Activity", label: "Average Daily Steps",
                currentValue: await stepAverage(in: range, history: history),
                previousValue: await stepAverage(in: previous, history: history)
            )
        ]
        let trends = [
            make("restingHR", "Cardiovascular", "Resting Heart Rate", .restingHeartRate, "count/min", .average, 1, "bpm"),
            make("hrv", "Cardiovascular", "Heart Rate Variability", .heartRateVariabilitySDNN, "ms", .average, 0, "ms"),
            make("weight", "Body Measurements", "Average Weight", .bodyMass, "lb", .average, 1, "lb")
        ]
        for definition in trends {
            results.append(.init(
                id: definition.id, section: definition.section, label: definition.label,
                currentValue: await quantityValue(definition, in: range, history: history),
                previousValue: await quantityValue(definition, in: previous, history: history)
            ))
        }
        if !Task.isCancelled { trendMetrics = results }
    }

    /// Comparisons use the prior night. Recovery uses the same full sleep day as Home.
    func comparisonSeries(
        for metric: HealthComparisonMetric, in range: StatisticsDateRange
    ) async throws -> HealthComparisonSeries {
        try await dailySeries(for: metric, in: range, priorNightOnly: true)
    }

    func recoverySeries(
        for metric: HealthComparisonMetric, in range: StatisticsDateRange
    ) async throws -> HealthComparisonSeries {
        try await dailySeries(for: metric, in: range, priorNightOnly: false)
    }

    private func dailySeries(
        for metric: HealthComparisonMetric, in range: StatisticsDateRange, priorNightOnly: Bool
    ) async throws -> HealthComparisonSeries {
        guard isAvailable else { throw HealthComparisonError.unavailable }
        let calendar = Calendar.current
        let sleepType = HKCategoryType(.sleepAnalysis)
        let quantityType = metric.quantityType
        let type: HKObjectType = quantityType.map { $0 as HKObjectType } ?? sleepType
        let earliest: Date?
        if #available(iOS 27.0, *) {
            earliest = try await healthStore.earliestAuthorizedSampleDate(for: [type])[type]
        } else {
            earliest = nil
        }
        try Task.checkCancellation()

        let requestedStart = metric == .sleep ? SleepHistory.window(for: range, calendar: calendar).start : range.start
        let limited = earliest.map { $0 > requestedStart } ?? false
        guard let window = HealthComparisonSeries.window(
            for: metric, in: range, earliest: earliest, calendar: calendar
        ) else {
            return HealthComparisonSeries(values: [:], limited: limited)
        }

        let values: [Date: Double]
        do {
            if let quantityType {
                if metric.usesDailyTotal {
                    values = try await dailyTotals(quantityType, unit: metric.unit, in: window, calendar: calendar)
                } else {
                    values = try await discreteDailyAverages(
                        for: metric, in: window, earliest: earliest, calendar: calendar
                    )
                }
            } else {
                let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: [])
                let samples = try await categorySamples(sleepType, predicate: predicate)
                values = HealthComparisonSeries.sleepValues(
                    samples: samples, in: window, priorNightOnly: priorNightOnly, calendar: calendar
                )
            }
        } catch let error as HKError where error.code == .errorNoData {
            return HealthComparisonSeries(values: [:], limited: limited)
        }
        try Task.checkCancellation()
        return HealthComparisonSeries(values: values, limited: limited)
    }

    private func discreteDailyAverages(
        for metric: HealthComparisonMetric, in window: StatisticsDateRange, earliest: Date?, calendar: Calendar
    ) async throws -> [Date: Double] {
        guard let type = metric.quantityType, !metric.usesDailyTotal else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: [])
        let samples = try await quantitySamples(type, predicate: predicate)
        try Task.checkCancellation()
        let seriesReadings = try await expandedReadings(for: type, samples: samples)
        return HealthComparisonSeries.dailyAverages(
            samples: samples, seriesReadings: seriesReadings, metric: metric,
            in: window, earliest: earliest, calendar: calendar
        )
    }

    private func expandedReadings(
        for type: HKQuantityType, samples: [HKQuantitySample]
    ) async throws -> [HealthComparisonSeries.QuantityReading] {
        let seriesIDs = Set(samples.lazy.filter { $0.count > 1 }.map(\.uuid))
        guard !seriesIDs.isEmpty else { return [] }
        let query = HKQuantitySeriesSampleQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: HKQuery.predicateForObjects(with: seriesIDs))
        )
        var readings: [HealthComparisonSeries.QuantityReading] = []
        for try await entry in query.results(for: healthStore) {
            try Task.checkCancellation()
            readings.append(.init(quantity: entry.quantity, interval: entry.dateInterval))
        }
        return readings
    }

    private func dailyTotals(
        _ type: HKQuantityType, unit: HKUnit, in range: StatisticsDateRange, calendar: Calendar
    ) async throws -> [Date: Double] {
        let predicate = HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: [])
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: predicate),
            options: .cumulativeSum,
            anchorDate: range.end,
            intervalComponents: DateComponents(calendar: calendar, timeZone: calendar.timeZone, day: 1)
        )
        // Let HealthKit combine samples from multiple sources before summing each day.
        let results = try await query.result(for: healthStore)
        var values: [Date: Double] = [:]
        results.enumerateStatistics(from: range.start, to: range.end) { statistics, _ in
            guard range.contains(statistics.startDate),
                  let total = statistics.sumQuantity()?.doubleValue(for: unit),
                  total.isFinite, total >= 0 else { return }
            values[calendar.startOfDay(for: statistics.startDate)] = total
        }
        return values
    }

    /// Only reads measurements the user already shares with the journal.
    func weeklyHealth(in range: StatisticsDateRange) async -> WeeklyHealth {
        let sleepType = HKCategoryType(.sleepAnalysis)
        let heartType = HKQuantityType(.restingHeartRate)
        guard isAvailable,
              let history = await historyLimits(for: [sleepType, heartType]),
              !Task.isCancelled else {
            return WeeklyHealth(metrics: [])
        }
        let calendar = Calendar.autoupdatingCurrent
        let sleep = await sleepData(in: range, history: history, calendar: calendar)
        var heartRate: [WeeklyHealth.DatedHeartRate] = []
        let heartWindow = HealthHistory.completeDays(
            for: range, earliest: history.bounds[heartType], calendar: calendar
        )
        if let heartWindow, !Task.isCancelled,
           let daily = try? await discreteDailyAverages(
               for: .restingHeartRate, in: heartWindow, earliest: history.bounds[heartType], calendar: calendar
           ) {
            heartRate = daily.map { .init(date: $0.key, beatsPerMinute: $0.value) }
        }
        return WeeklyHealth.summarize(
            sleep: sleep?.summary,
            restingHeartRate: heartRate,
            sleepLimited: sleep?.limited ?? false,
            restingHeartRateLimited: heartWindow != range,
            calendar: calendar
        )
    }

    private func sleepData(
        in range: StatisticsDateRange, history: HealthHistory,
        calendar: Calendar = .autoupdatingCurrent
    ) async -> (summary: SleepHistory, limited: Bool)? {
        let requested = SleepHistory.window(for: range, calendar: calendar)
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
              let window = HealthHistory.completeDays(
                  for: requested, earliest: history.bounds[type], calendar: calendar
              ) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: [])
        guard let samples = try? await categorySamples(type, predicate: predicate) else { return nil }
        return (SleepHistory(samples: samples, window: window, calendar: calendar), window != requested)
    }

    private func sleepValue(in range: StatisticsDateRange, history: HealthHistory, average: Bool) async -> String? {
        guard let sleep = await sleepData(in: range, history: history),
              let mean = sleep.summary.averageMinutes else { return nil }
        let duration = durationText(average ? mean : Double(sleep.summary.totalMinutes))
        let count = sleep.summary.dayCount
        let value = duration + (count == 1 ? " · 1 day" : " · \(count) days")
        return HealthHistory.annotate(value, limited: sleep.limited)
    }

    private func stateOfMindTimelineSummary(
        in range: StatisticsDateRange
    ) async -> HealthTimelineSummary? {
        guard #available(iOS 18.0, *) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: .strictStartDate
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
        in range: StatisticsDateRange, history: HealthHistory
    ) async -> HealthTimelineSummary? {
        let systolicType = HKQuantityType(.bloodPressureSystolic)
        let diastolicType = HKQuantityType(.bloodPressureDiastolic)
        let earliest = [history.bounds[systolicType], history.bounds[diastolicType]].compactMap { $0 }.max()
        guard let allowed = HealthHistory.window(for: range, earliest: earliest) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: allowed.start, end: allowed.end, options: .strictStartDate
        )
        // Read permission is granted for the two component quantity types.
        let query = HKSampleQueryDescriptor(
            predicates: [.correlation(type: HKCorrelationType(.bloodPressure), predicate: predicate)],
            sortDescriptors: []
        )
        guard let readings = try? await query.result(for: healthStore) else { return nil }
        return Self.latestBloodPressure(in: allowed, readings: readings)
    }

    static func latestBloodPressure(
        in range: StatisticsDateRange, readings: [HKCorrelation]
    ) -> HealthTimelineSummary? {
        let systolicType = HKQuantityType(.bloodPressureSystolic)
        let diastolicType = HKQuantityType(.bloodPressureDiastolic)
        let unit = HKUnit.millimeterOfMercury()
        for reading in readings.sorted(by: { $0.endDate > $1.endDate }) {
            guard range.contains(reading.startDate), range.contains(reading.endDate),
                  let systolic = reading.objects(for: systolicType).first as? HKQuantitySample,
                  let diastolic = reading.objects(for: diastolicType).first as? HKQuantitySample,
                  range.contains(systolic.startDate), range.contains(systolic.endDate),
                  range.contains(diastolic.startDate), range.contains(diastolic.endDate) else { continue }
            let top = systolic.quantity.doubleValue(for: unit).formatted(.number.precision(.fractionLength(0)))
            let bottom = diastolic.quantity.doubleValue(for: unit).formatted(.number.precision(.fractionLength(0)))
            return .init(
                id: "health-blood-pressure", timestamp: reading.endDate,
                title: "Blood Pressure", detail: "\(top)/\(bottom) mmHg"
            )
        }
        return nil
    }

    private func latestQuantityTimelineSummary(
        id: String,
        title: String,
        identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        digits: Int,
        suffix: String,
        in requested: StatisticsDateRange, history: HealthHistory
    ) async -> HealthTimelineSummary? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier),
              let range = HealthHistory.window(for: requested, earliest: history.bounds[type]) else { return nil }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: .strictStartDate
        )
        guard let sample = (try? await quantitySamples(type, predicate: predicate))?
            .max(by: { $0.endDate < $1.endDate }) else { return nil }
        let value = sample.quantity.doubleValue(for: unit)
            .formatted(.number.precision(.fractionLength(digits)))
        return .init(id: "health-\(id)", timestamp: sample.endDate, title: title, detail: "\(value) \(suffix)")
    }

    private func quantityValue(
        _ definition: QuantityDefinition, in range: StatisticsDateRange, history: HealthHistory
    ) async -> String? {
        await history.value(for: definition.type, in: range) { allowed in
            guard let number = try? await fetchQuantity(definition, in: allowed) else { return nil }
            return definition.format(number)
        }
    }

    private func stepAverage(in range: StatisticsDateRange, history: HealthHistory) async -> String? {
        await dailyQuantityAverage(.stepCount, unit: .count(), in: range, history: history) {
            $0.formatted(.number.precision(.fractionLength(0)))
        }
    }

    private func dailyQuantityAverage(
        _ identifier: HKQuantityTypeIdentifier, unit: HKUnit, in range: StatisticsDateRange,
        history: HealthHistory, format: (Double) -> String
    ) async -> String? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else { return nil }
        return await history.value(for: type, in: range, daily: true) { allowed in
            guard let totals = try? await dailyTotals(type, unit: unit, in: allowed, calendar: .autoupdatingCurrent),
                  let average = Self.averageDailyTotals(totals) else {
                return nil
            }
            return format(average)
        }
    }

    static func averageDailyTotals(_ totals: [Date: Double]) -> Double? {
        guard !totals.isEmpty else { return nil }
        return totals.values.reduce(0, +) / Double(totals.count)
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
            withStart: range.start, end: range.end, options: .strictStartDate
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

    private func mindfulDuration(in range: StatisticsDateRange, history: HealthHistory) async -> String? {
        guard let type = HKObjectType.categoryType(forIdentifier: .mindfulSession) else { return nil }
        return await history.value(for: type, in: range) { allowed in
            await categoryDuration(type, in: allowed)
        }
    }

    private func categoryDuration(_ type: HKCategoryType, in range: StatisticsDateRange) async -> String? {
        let predicate = HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: [])
        let samples: [HKCategorySample]
        do { samples = try await categorySamples(type, predicate: predicate) }
        catch { return nil }

        let intervals = samples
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
        in requested: StatisticsDateRange, history: HealthHistory
    ) async -> HealthDataAvailability {
        let type = HKQuantityType(identifier)
        guard let range = HealthHistory.window(for: requested, earliest: history.bounds[type]) else {
            return .init(id: id, label: label, count: 0, unit: unit, limited: true)
        }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: .strictStartDate
        )
        let samples = (try? await quantitySamples(type, predicate: predicate)) ?? []
        let count: Int
        switch unit {
        case .days:
            count = uniqueDayCount(samples.map(\.startDate), in: range)
        case .readings:
            count = samples.count
        }
        return .init(id: id, label: label, count: count, unit: unit, limited: range != requested)
    }

    private func stateOfMindAvailability(
        in requested: StatisticsDateRange, history: HealthHistory
    ) async -> HealthDataAvailability {
        guard #available(iOS 18.0, *) else {
            return .init(id: "stateOfMindDays", label: "State of Mind", count: 0, unit: .days)
        }
        guard let range = HealthHistory.window(for: requested, earliest: history.bounds[HKObjectType.stateOfMindType()]) else {
            return .init(id: "stateOfMindDays", label: "State of Mind", count: 0, unit: .days, limited: true)
        }
        let predicate = HKQuery.predicateForSamples(
            withStart: range.start, end: range.end, options: .strictStartDate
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
            count: uniqueDayCount(dates, in: range), unit: .days, limited: range != requested
        )
    }

    private func uniqueDayCount(
        _ dates: [Date],
        in range: StatisticsDateRange
    ) -> Int {
        StatisticsEngine.symptomDayCount(timestamps: dates, in: range)
    }

    private func workoutValue(in range: StatisticsDateRange) async -> String? {
        let predicate = HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: .strictStartDate)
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

    private func stateOfMindValue(in range: StatisticsDateRange, history: HealthHistory) async -> String? {
        guard #available(iOS 18.0, *) else { return nil }
        return await history.value(for: HKObjectType.stateOfMindType(), in: range) { allowed in
            await stateOfMindAverage(in: allowed)
        }
    }

    @available(iOS 18.0, *)
    private func stateOfMindAverage(in range: StatisticsDateRange) async -> String? {
        let predicate = HKQuery.predicateForSamples(withStart: range.start, end: range.end, options: .strictStartDate)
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

            Section {
                NavigationLink("Laboratory Results") { LabResultsView() }
                NavigationLink("Mobility & Fitness") { ExpandedHealthView() }
                NavigationLink("Manual Assessments") { ManualAssessmentsView() }
            } header: {
                Text("Additional measurements")
            } footer: {
                Text("Choose individual Apple Health measurements or record an assessment in your journal without connecting Apple Health.")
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
