import Combine
import Foundation
import HealthKit

enum ExpandedMetric: String, CaseIterable, Identifiable {
    case steadiness
    case falls
    case walkDistance
    case cardioFitness
    case recovery

    var id: String { rawValue }

    var label: String {
        switch self {
        case .steadiness: "Walking Steadiness"
        case .falls: "Recorded Falls"
        case .walkDistance: "Six-Minute Walk Distance"
        case .cardioFitness: "Cardio Fitness (VO₂ Max)"
        case .recovery: "One-Minute Heart Rate Recovery"
        }
    }

    var type: HKQuantityType {
        switch self {
        case .steadiness: HKQuantityType(.appleWalkingSteadiness)
        case .falls: HKQuantityType(.numberOfTimesFallen)
        case .walkDistance: HKQuantityType(.sixMinuteWalkTestDistance)
        case .cardioFitness: HKQuantityType(.vo2Max)
        case .recovery: HKQuantityType(.heartRateRecoveryOneMinute)
        }
    }

    var unit: HKUnit {
        switch self {
        case .steadiness: .percent()
        case .falls: .count()
        case .walkDistance: .meter()
        case .cardioFitness:
            HKUnit.literUnit(with: .milli)
                .unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        case .recovery: HKUnit.count().unitDivided(by: .minute())
        }
    }

    func format(_ value: Double) -> String {
        let displayValue = self == .steadiness ? HealthKitService.displayValue(value, healthKitUnit: "%") : value
        let number = displayValue.formatted(.number.precision(.fractionLength(0...1)))
        switch self {
        case .steadiness: return number + "%"
        case .falls: return number + (value == 1 ? " fall" : " falls")
        case .walkDistance: return number + " m"
        case .cardioFitness: return number + " mL/kg/min"
        case .recovery: return number + " bpm"
        }
    }
}

struct ExpandedReading: Identifiable {
    let id: UUID
    let date: Date
    let value: String
}

struct ExpandedHistory {
    let readings: [ExpandedReading]
    let limited: Bool

    static func from(
        samples: [HKQuantitySample],
        metric: ExpandedMetric,
        range: StatisticsDateRange,
        earliest: Date? = nil,
        now: Date = .now
    ) -> ExpandedHistory {
        let limited = earliest.map { $0 > range.start } ?? false
        guard let window = HealthHistory.window(for: range, earliest: earliest) else {
            return ExpandedHistory(readings: [], limited: limited)
        }

        let type = metric.type
        let unit = metric.unit
        var seen = Set<UUID>()
        let readings: [ExpandedReading] = samples.compactMap { sample in
            guard sample.quantityType == type, window.contains(sample.startDate),
                  sample.startDate <= now, sample.quantity.is(compatibleWith: unit),
                  seen.insert(sample.uuid).inserted else { return nil }
            let value = sample.quantity.doubleValue(for: unit)
            guard value.isFinite else { return nil }
            return ExpandedReading(id: sample.uuid, date: sample.startDate, value: metric.format(value))
        }
        return ExpandedHistory(readings: readings.sorted { first, second in
            if first.date != second.date { return first.date > second.date }
            return first.id.uuidString < second.id.uuidString
        }, limited: limited)
    }
}

@MainActor
final class ExpandedHealthService: ObservableObject {
    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func request(_ metric: ExpandedMetric) async throws {
        guard isAvailable else { throw ExpandedHealthError.unavailable }
        try await store.requestAuthorization(toShare: [], read: [metric.type])
    }

    func load(_ metric: ExpandedMetric, in range: StatisticsDateRange) async throws -> ExpandedHistory {
        guard isAvailable else { throw ExpandedHealthError.unavailable }
        let type = metric.type
        let earliest: Date?
        if #available(iOS 27.0, *) {
            let history = await HealthHistory.load {
                try await store.earliestAuthorizedSampleDate(for: [type])
            }
            try Task.checkCancellation()
            guard let history else { throw ExpandedHealthError.historyUnavailable }
            earliest = history.bounds[type]
        } else {
            earliest = nil
        }

        let now = Date.now
        var samples: [HKQuantitySample] = []
        if let window = HealthHistory.window(for: range, earliest: earliest), window.start <= now {
            let filter = HKQuery.predicateForSamples(
                withStart: window.start, end: window.end, options: .strictStartDate
            )
            let query = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: filter)],
                                                sortDescriptors: [])
            samples = try await query.result(for: store)
            try Task.checkCancellation()
        }
        return ExpandedHistory.from(samples: samples, metric: metric, range: range, earliest: earliest, now: now)
    }
}

private enum ExpandedHealthError: LocalizedError {
    case unavailable
    case historyUnavailable

    var errorDescription: String? {
        switch self {
        case .unavailable: "Apple Health is unavailable on this device."
        case .historyUnavailable: "Couldn’t check Apple Health history limits. Try again later."
        }
    }
}
