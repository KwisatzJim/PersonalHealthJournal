import Foundation
import HealthKit

/// A summary of recorded sleep in evening-to-evening windows.
struct SleepHistory {
    /// Each key is midnight on the local date of that sleep day's 6 p.m. end.
    let dailyMinutes: [Date: Int]
    let lastEnd: Date?

    var dayCount: Int { dailyMinutes.count }
    var totalMinutes: Int { dailyMinutes.values.reduce(0, +) }

    var averageMinutes: Double? {
        guard dayCount > 0 else { return nil }
        return Double(totalMinutes) / Double(dayCount)
    }

    private enum Stage: Int {
        case unspecified
        case core
        case deep
        case rem

        init?(healthKitValue: Int) {
            switch healthKitValue {
            case HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue: self = .unspecified
            case HKCategoryValueSleepAnalysis.asleepCore.rawValue: self = .core
            case HKCategoryValueSleepAnalysis.asleepDeep.rawValue: self = .deep
            case HKCategoryValueSleepAnalysis.asleepREM.rawValue: self = .rem
            default: return nil
            }
        }
    }

    private struct Boundary {
        let date: Date
        let stage: Stage
        let change: Int
    }

    /// A journal date includes sleep starting the previous evening.
    static func window(
        for range: StatisticsDateRange,
        calendar: Calendar = .autoupdatingCurrent
    ) -> StatisticsDateRange {
        func previousEvening(of date: Date) -> Date {
            let day = calendar.startOfDay(for: date)
            let previousDay = calendar.date(byAdding: .day, value: -1, to: day)!
            return evening(on: previousDay, calendar: calendar)
        }

        return StatisticsDateRange(
            start: previousEvening(of: range.start),
            end: previousEvening(of: range.end)
        )
    }

    init(
        samples: [HKCategorySample],
        window: StatisticsDateRange,
        calendar: Calendar = .autoupdatingCurrent,
        untilNoon: Bool = false
    ) {
        var boundaries = [Boundary]()
        boundaries.reserveCapacity(samples.count * 2)
        for sample in samples {
            guard let stage = Stage(healthKitValue: sample.value) else { continue }
            let start = max(window.start, sample.startDate)
            let end = min(window.end, sample.endDate)
            guard start < end else { continue }
            boundaries.append(Boundary(date: start, stage: stage, change: 1))
            boundaries.append(Boundary(date: end, stage: stage, change: -1))
        }
        boundaries.sort { $0.date < $1.date }

        var durationsByDay: [Date: [Stage: TimeInterval]] = [:]
        var activeStages: [Stage: Int] = [:]
        var previous = window.start
        var dayEnd = window.start
        var countedDayEnd = window.start
        var lastCountedEnd: Date?

        for boundary in boundaries {
            // Count each span once. A specific stage takes precedence over
            // unspecified sleep. The other ties use a stable order for rounding.
            if previous < boundary.date,
               let stage = activeStages.keys.max(by: { $0.rawValue < $1.rawValue }) {
                var start = previous
                while start < boundary.date {
                    if start >= dayEnd {
                        dayEnd = Self.endOfSleepDay(containing: start, calendar: calendar)
                        if untilNoon {
                            countedDayEnd = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: dayEnd)!
                        } else {
                            countedDayEnd = dayEnd
                        }
                    }
                    let end = min(boundary.date, dayEnd)
                    let countedEnd = min(end, countedDayEnd)
                    if start < countedEnd {
                        durationsByDay[dayEnd, default: [:]][stage, default: 0] += countedEnd.timeIntervalSince(start)
                        lastCountedEnd = countedEnd
                    }
                    start = end
                }
            }

            let count = activeStages[boundary.stage, default: 0] + boundary.change
            activeStages[boundary.stage] = count == 0 ? nil : count
            previous = boundary.date
        }

        var minutesByDate: [Date: Int] = [:]
        for (dayEnd, stages) in durationsByDay {
            minutesByDate[calendar.startOfDay(for: dayEnd)] = Self.roundedMinutes(
                stageDurations: Array(stages.values)
            )
        }
        dailyMinutes = minutesByDate
        lastEnd = lastCountedEnd
    }

    /// Match the Home total by rounding each stage to a whole minute.
    static func roundedMinutes(stageDurations: [TimeInterval]) -> Int {
        stageDurations.reduce(0) { $0 + Int(ceil($1 / 60)) }
    }

    private static func endOfSleepDay(containing date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let today = evening(on: day, calendar: calendar)
        if date < today { return today }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
        return evening(on: tomorrow, calendar: calendar)
    }

    private static func evening(on day: Date, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day)!
    }
}
