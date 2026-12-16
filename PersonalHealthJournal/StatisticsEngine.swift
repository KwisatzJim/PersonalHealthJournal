import Foundation

struct NumericSummary: Equatable {
    let count: Int
    let mean: Double?
    let median: Double?
    let minimum: Double?
    let maximum: Double?

    var range: Double? {
        guard let minimum, let maximum else { return nil }
        return maximum - minimum
    }
}

struct StatisticsDateRange: Equatable {
    let start: Date
    let end: Date

    func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }

    static func lastDays(
        _ numberOfDays: Int,
        endingOn date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> StatisticsDateRange {
        precondition(numberOfDays > 0)
        let end = calendar.dateInterval(of: .day, for: date)!.end
        let first = calendar.date(byAdding: .day, value: -numberOfDays, to: end)!
        return StatisticsDateRange(start: calendar.startOfDay(for: first), end: end)
    }

    static func sevenDays(endingOn date: Date, calendar: Calendar = .autoupdatingCurrent) -> Self {
        lastDays(7, endingOn: date, calendar: calendar)
    }

    static func thirtyDays(endingOn date: Date, calendar: Calendar = .autoupdatingCurrent) -> Self {
        lastDays(30, endingOn: date, calendar: calendar)
    }

    static func ninetyDays(endingOn date: Date, calendar: Calendar = .autoupdatingCurrent) -> Self {
        lastDays(90, endingOn: date, calendar: calendar)
    }

    var previousPeriod: StatisticsDateRange {
        previousPeriod(calendar: .autoupdatingCurrent)
    }

    func dayCount(calendar: Calendar) -> Int {
        // Midnight can be skipped. Compare equivalent local times on both dates.
        guard let first = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: start),
              let last = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: end) else { return 0 }
        return calendar.dateComponents([.day], from: first, to: last).day ?? 0
    }

    func previousPeriod(calendar: Calendar) -> StatisticsDateRange {
        let days = dayCount(calendar: calendar)
        if days > 0, start == calendar.startOfDay(for: start), end == calendar.startOfDay(for: end),
           let previous = calendar.date(byAdding: .day, value: -days, to: start) {
            return StatisticsDateRange(start: calendar.startOfDay(for: previous), end: start)
        }
        if days > 0, calendar.date(byAdding: .day, value: days, to: start) == end,
           let previous = calendar.date(byAdding: .day, value: -days, to: start) {
            return StatisticsDateRange(start: previous, end: start)
        }
        return StatisticsDateRange(start: start.addingTimeInterval(-end.timeIntervalSince(start)), end: start)
    }
}

struct PeriodComparison: Equatable {
    let currentMean: Double?
    let previousMean: Double?
    let absoluteChange: Double?
    let percentChange: Double?
}

struct DataCompleteness: Equatable {
    let recordedDays: Int
    let expectedDays: Int

    var fraction: Double {
        guard expectedDays > 0 else { return 0 }
        return Double(recordedDays) / Double(expectedDays)
    }
}

struct PairedMeasurement: Equatable {
    let value: Double
    let group: Int
}

struct GroupedSummary: Equatable {
    let group: Int
    let summary: NumericSummary
}

enum StatisticsEngine {
    static func summary<S: Sequence>(of values: S) -> NumericSummary where S.Element: BinaryInteger {
        summary(of: values.map(Double.init))
    }

    static func summary<S: Sequence>(of values: S) -> NumericSummary where S.Element == Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else {
            return NumericSummary(count: 0, mean: nil, median: nil, minimum: nil, maximum: nil)
        }

        let count = sorted.count
        let middle = count / 2
        let median = count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]

        return NumericSummary(
            count: count,
            mean: sorted.reduce(0, +) / Double(count),
            median: median,
            minimum: sorted.first,
            maximum: sorted.last
        )
    }

    static func frequency<Value: Hashable>(of values: some Sequence<Value>) -> [Value: Int] {
        values.reduce(into: [:]) { counts, value in
            counts[value, default: 0] += 1
        }
    }

    static func symptomDayCount(
        timestamps: some Sequence<Date>,
        in range: StatisticsDateRange,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Int {
        Set(
            timestamps
                .filter(range.contains)
                .map(calendar.startOfDay(for:))
        ).count
    }

    static func severityDistribution(
        _ severities: some Sequence<Int>
    ) -> [Int: Int] {
        frequency(of: severities)
    }

    static func episodeDuration(start: Date, end: Date) -> TimeInterval {
        max(0, end.timeIntervalSince(start))
    }

    static func peakSeverity(_ severities: some Sequence<Int>) -> Int? {
        severities.max()
    }

    static func comparePeriods(
        current: some Sequence<Double>,
        previous: some Sequence<Double>
    ) -> PeriodComparison {
        let currentMean = summary(of: current).mean
        let previousMean = summary(of: previous).mean
        let absoluteChange = currentMean.flatMap { currentValue in
            previousMean.map { currentValue - $0 }
        }
        let percentChange: Double?
        if let absoluteChange, let previousMean, previousMean != 0 {
            percentChange = absoluteChange / previousMean
        } else {
            percentChange = nil
        }

        return PeriodComparison(
            currentMean: currentMean,
            previousMean: previousMean,
            absoluteChange: absoluteChange,
            percentChange: percentChange
        )
    }

    static func groupedSummaries(
        _ measurements: some Sequence<PairedMeasurement>
    ) -> [GroupedSummary] {
        Dictionary(grouping: measurements, by: \.group)
            .map { group, values in
                GroupedSummary(
                    group: group,
                    summary: summary(of: values.map(\.value))
                )
            }
            .sorted { $0.group < $1.group }
    }

    static func dataCompleteness(
        recordedDates: some Sequence<Date>,
        in range: StatisticsDateRange,
        calendar: Calendar = .autoupdatingCurrent
    ) -> DataCompleteness {
        let expectedDays = max(0, range.dayCount(calendar: calendar))
        let recordedDays = symptomDayCount(
            timestamps: recordedDates,
            in: range,
            calendar: calendar
        )
        return DataCompleteness(
            recordedDays: min(recordedDays, expectedDays),
            expectedDays: expectedDays
        )
    }
}
