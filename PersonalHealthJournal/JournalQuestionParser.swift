import Foundation

enum JournalQuestionIntent: Equatable {
    case first, last, dates, count, frequent, change, medicationChange
    case measureChange(JournalMeasure)
}

enum JournalMeasure: String, Equatable {
    case mood, energy, sleep, functionalImpact, mentalEffort
}

struct JournalQuestionPlan: Equatable {
    let intent: JournalQuestionIntent
    let symptomID: UUID?
    let range: StatisticsDateRange?
}

/// Recognizes a supported English question and its complete date constraint.
/// Other wording stays on the existing reviewed question path.
enum JournalQuestionParser {
    static func parse(
        _ question: String, definitions: [SymptomDefinition], today: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) -> JournalQuestionPlan? {
        let text = question.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: english)
        let allWords = withoutPoliteOpening(words(text))
        if let separator = allWords.firstIndex(where: { $0 == "after" || $0 == "since" }),
           isMedicationAnchor(Array(allWords.dropFirst(separator + 1))) {
            return medicationPlan(Array(allWords.prefix(separator)), definitions: definitions)
        }

        guard let dated = dateConstraint(in: text, today: today, calendar: calendar) else { return nil }
        let questionWords = withoutPoliteOpening(words(dated.remainder))
        guard var subject = subject(in: questionWords, definitions: definitions) else { return nil }
        let hasDates = dated.range != nil || dated.allTime
        if subject.id != nil, measureChange(in: questionWords) != nil {
            // A custom symptom can share a measure name. Only use a more
            // specific measure phrase when the symptom reading does not fit.
            guard intent(in: subject.words, named: true, dated: hasDates) == nil else { return nil }
            subject = (nil, questionWords)
        }
        guard let intent = intent(in: subject.words, named: subject.id != nil, dated: hasDates) else { return nil }
        let lifetime = dated.allTime || subject.words.contains("ever")
        if lifetime {
            guard dated.range == nil, [.first, .last, .dates, .count, .frequent].contains(intent) else { return nil }
            return JournalQuestionPlan(intent: intent, symptomID: subject.id, range: nil)
        }
        let selectedRange: StatisticsDateRange?
        switch intent {
        case .count, .frequent:
            selectedRange = dated.range ?? rolling(30, component: .day, today: today, calendar: calendar)
        case .change, .measureChange:
            if dated.range != nil && dated.rolling == nil {
                selectedRange = dated.range
            } else {
                guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: today)) else {
                    return nil
                }
                let span = dated.rolling ?? (quantity: 30, component: .day)
                selectedRange = rolling(span.quantity, component: span.component, today: yesterday, calendar: calendar)
            }
        default:
            selectedRange = dated.range
        }
        return JournalQuestionPlan(intent: intent, symptomID: subject.id, range: selectedRange)
    }

    private static let english = Locale(identifier: "en_US_POSIX")

    private static func words(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func withoutPoliteOpening(_ tokens: [String]) -> [String] {
        guard tokens.count > 2, ["can", "could", "would"].contains(tokens[0]), tokens[1] == "you" else {
            return tokens
        }
        return Array(tokens.dropFirst(2))
    }

    private static func contains(_ phrase: [String], in tokens: [String]) -> Bool {
        !matches(phrase, in: tokens).isEmpty
    }

    private static func matches(_ phrase: [String], in tokens: [String]) -> [Range<Int>] {
        guard !phrase.isEmpty, phrase.count <= tokens.count else { return [] }
        return (0...(tokens.count - phrase.count)).compactMap { start in
            let range = start..<(start + phrase.count)
            return zip(phrase, tokens[range]).allSatisfy(sameWord) ? range : nil
        }
    }

    private static func sameWord(_ canonical: String, _ input: String) -> Bool {
        if canonical == input { return true }
        if canonical.count < 3 { return false }
        if input == canonical + "s" || input == canonical + "es" { return true }
        return canonical.hasSuffix("y") && input == String(canonical.dropLast()) + "ies"
    }

    private struct NameMatch {
        let id: UUID
        let range: Range<Int>
    }

    private static func subject(
        in tokens: [String], definitions: [SymptomDefinition]
    ) -> (id: UUID?, words: [String])? {
        let found = definitions.flatMap { definition in
            names(for: definition.name).flatMap { name in
                matches(name, in: tokens).map { NameMatch(id: definition.id, range: $0) }
            }
        }
        let longest = found.filter { match in
            !found.contains { other in
                other.range.count > match.range.count && other.range.lowerBound <= match.range.lowerBound
                    && other.range.upperBound >= match.range.upperBound
            }
        }
        let ids = Set(longest.map(\.id))
        guard ids.count <= 1 else { return nil }
        let removed = Set(longest.flatMap(\.range))
        return (ids.first, tokens.indices.filter { !removed.contains($0) }.map { tokens[$0] })
    }

    private static func names(for name: String) -> [[String]] {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: english)
        var aliases = [words(folded)] + folded.split(separator: "/").map { words(String($0)) }
        switch folded {
        case "headache": aliases += [["head", "ache"]]
        case "dizziness / vertigo": aliases += [["dizzy"]]
        case "memory difficulty": aliases += [["memory"], ["memory", "problem"], ["trouble", "remembering"]]
        case "concentration difficulty": aliases += [["concentration"], ["trouble", "concentrating"]]
        case "word-finding difficulty": aliases += [["word", "finding"], ["trouble", "finding", "words"]]
        default: break
        }
        return aliases
    }

    private static let sharedWords: Set<String> = [
        "a", "an", "the", "i", "ive", "my", "me", "we", "our", "it", "they",
        "did", "do", "does", "was", "were", "is", "are", "have", "has", "had", "been", "gotten",
        "ever", "get", "got", "getting", "experience", "experienced", "experiencing",
        "notice", "noticed", "feel", "felt", "log", "logs", "logged", "logging",
        "record", "records", "recorded", "recording", "report", "reported", "note", "noted",
        "with", "of", "in", "for", "any", "symptom", "symptoms", "rating", "ratings",
        "journal", "entries", "entry", "list", "show", "please", "tell", "s", "ve",
        "happened", "happen", "episode", "episodes", "spell", "spells", "occurrence", "occur", "occurred",
        "occurring", "appear", "appeared"
    ]

    private static let dateIntentWords: Set<String> = [
        "first", "earliest", "start", "started", "begin", "began", "last", "latest", "recent",
        "most", "recently", "when", "date", "dates", "day", "days", "which", "what", "on"
    ]

    private static let frequencyWords: Set<String> = [
        "which", "what", "how", "many", "much", "often", "frequently", "frequent", "frequency",
        "most", "common", "commonly", "top", "day", "days", "time", "times", "on", "count"
    ]

    private static let changeWords: Set<String> = [
        "which", "what", "how", "change", "changed", "changes", "changing",
        "improve", "improved", "improving", "improvement", "worse", "worsen", "worsened",
        "worsening", "better", "getting", "different", "differ", "trend", "trends", "trending", "compare",
        "severity", "severe", "more", "less", "up", "down", "about"
    ]

    private static func intent(in tokens: [String], named: Bool, dated: Bool) -> JournalQuestionIntent? {
        let set = Set(tokens)
        let generalSymptoms = set.contains("symptoms") || set.contains("symptom")
        func fits(_ candidates: Set<String>) -> Bool { set.isSubset(of: sharedWords.union(candidates)) }
        if generalSymptoms, !named, fits(frequencyWords), !set.isDisjoint(with: ["which", "what"]),
           set.contains("most") || set.contains("top") {
            return .frequent
        }
        if named, fits(frequencyWords),
           !set.isDisjoint(with: ["how", "count"]),
           !set.isDisjoint(with: ["many", "often", "frequently", "frequent", "frequency", "count"]) {
            return .count
        }
        if named, fits(dateIntentWords), !set.isDisjoint(with: ["when", "date", "dates", "day", "days", "first", "last", "latest"]) {
            let first = !set.isDisjoint(with: ["first", "earliest", "start", "started", "begin", "began"])
            let mostRecent = contains(["most", "recent"], in: tokens) || contains(["most", "recently"], in: tokens)
            guard !set.contains("most") || mostRecent else { return nil }
            let last = !set.isDisjoint(with: ["last", "latest"]) || mostRecent
            if (first && last) || (!last && !set.isDisjoint(with: ["recent", "recently"])) { return nil }
            if first { return .first }
            if last { return .last }
            let asksForDate = set.contains("when") || set.contains("days") || set.contains("dates")
                || set.contains("date") || contains(["what", "day"], in: tokens)
            return asksForDate ? .dates : nil
        }
        if named, dated, fits([]), let first = tokens.first,
           ["did", "have", "was", "were"].contains(first) {
            return .dates
        }
        if !named, let measure = measureChange(in: tokens) { return .measureChange(measure) }
        if (named || generalSymptoms), fits(changeWords), asksForRecordedChange(tokens) {
            return .change
        }
        return nil
    }

    private static func measureChange(in tokens: [String]) -> JournalMeasure? {
        let terms: [(JournalMeasure, [[String]])] = [
            (.mood, [["mood"]]),
            (.energy, [["energy"], ["energy", "level"]]),
            (.sleep, [["sleep"], ["sleep", "duration"], ["time", "asleep"]]),
            (.functionalImpact, [["functional", "impact"], ["impact", "on", "normal", "activities"], ["daily", "function"]]),
            (.mentalEffort, [["mental", "effort"], ["mental", "effort", "tolerance"], ["mental", "effort", "difficulty"]])
        ]
        var found: [JournalMeasure] = []
        let permitted = sharedWords.union(changeWords)
        for (measure, aliases) in terms {
            let locations = aliases.flatMap { matches($0, in: tokens) }
            guard !locations.isEmpty else { continue }
            let removed = Set(locations.flatMap { $0 })
            let otherWords = tokens.indices.filter { !removed.contains($0) }.map { tokens[$0] }
            if Set(otherWords).isSubset(of: permitted), asksForRecordedChange(otherWords) {
                found.append(measure)
            }
        }
        return found.count == 1 ? found[0] : nil
    }

    private static func asksForRecordedChange(_ tokens: [String]) -> Bool {
        let set = Set(tokens)
        guard hasChangeWord(set) else { return false }
        // Require wording about an observed change or a request to compare.
        // A goal such as "How do I improve sleep?" is a different question.
        if !set.isDisjoint(with: ["compare", "trend", "trends", "trending"]) { return true }
        if tokens.starts(with: ["what", "changed"]) { return true }
        return !set.isDisjoint(with: ["did", "has", "have", "had", "was", "were", "is", "are"])
    }

    private static func hasChangeWord(_ set: Set<String>) -> Bool {
        !set.isDisjoint(with: [
            "change", "changed", "changes", "changing", "improve", "improved", "improving",
            "improvement", "worse", "worsen", "worsened", "worsening", "better", "different",
            "differ", "trend", "trends", "trending", "compare"
        ])
    }

    private static func isMedicationAnchor(_ tokens: [String]) -> Bool {
        let set = Set(tokens)
        let allowed: Set<String> = [
            "a", "an", "the", "my", "i", "had", "was", "dose", "doses", "dosage",
            "medication", "medicine", "med", "meds", "change", "changed", "adjustment",
            "adjusted", "increase", "increased", "decrease", "decreased", "switch", "switched",
            "started", "stopped", "to", "in", "of", "went", "up", "down"
        ]
        return set.isSubset(of: allowed)
            && !set.isDisjoint(with: ["dose", "doses", "dosage", "medication", "medicine", "med", "meds"])
            && !set.isDisjoint(with: ["change", "changed", "adjustment", "adjusted", "increase", "increased", "decrease",
                                     "decreased", "switch", "switched", "started", "stopped", "up", "down"])
    }

    private static func medicationPlan(
        _ tokens: [String], definitions: [SymptomDefinition]
    ) -> JournalQuestionPlan? {
        guard measureChange(in: tokens) == nil, let subject = subject(in: tokens, definitions: definitions) else { return nil }
        let set = Set(subject.words)
        guard !set.contains("ever"), set.isSubset(of: sharedWords.union(changeWords)), asksForRecordedChange(subject.words) else { return nil }
        return JournalQuestionPlan(intent: .medicationChange, symptomID: subject.id, range: nil)
    }

    private struct DatedQuestion {
        let remainder: String
        let range: StatisticsDateRange?
        var allTime = false
        var rolling: (quantity: Int, component: Calendar.Component)?
    }

    private static let isoDate = #"[0-9]{4}-[0-9]{2}-[0-9]{2}"#
    private static let unit = #"days?|weeks?|months?|years?"#
    private static let number = #"[0-9]+|[a-z]+(?:[ -][a-z]+)?"#
    private static let relative = #"(?:(?:in|during|over|for|within)\s+)?(?:(?:the|my)\s+)?(?:last|past|previous)"#

    private static func dateConstraint(in text: String, today: Date, calendar: Calendar) -> DatedQuestion? {
        let end = calendar.startOfDay(for: today)
        let isoPatterns = [
            #"\bfrom\s+("# + isoDate + #")\s+(?:to|through|until)\s+("# + isoDate + #")\b"#,
            #"\bbetween\s+("# + isoDate + #")\s+and\s+("# + isoDate + #")\b"#,
            #"\bon\s+("# + isoDate + #")\b"#
        ]
        for pattern in isoPatterns {
            if let match = match(pattern, in: text) {
                guard let first = date(match.captures[0], calendar: calendar),
                      let last = date(match.captures.last!, calendar: calendar),
                      first <= last, last <= end,
                      let next = calendar.date(byAdding: .day, value: 1, to: last) else { return nil }
                return DatedQuestion(remainder: match.remainder, range: .init(start: first, end: calendar.startOfDay(for: next)))
            }
        }

        if let match = match(#"\bsince\s+("# + isoDate + #")\b"#, in: text) {
            guard let first = date(match.captures[0], calendar: calendar), first <= end,
                  let next = calendar.date(byAdding: .day, value: 1, to: end) else { return nil }
            return DatedQuestion(remainder: match.remainder,
                                 range: .init(start: first, end: calendar.startOfDay(for: next)))
        }

        if let match = match(#"\b"# + relative + #"\s+("# + number + #")\s+("# + unit + #")\b"#, in: text) {
            guard let quantity = integer(match.captures[0]), quantity > 0,
                  let component = component(match.captures[1]),
                  let range = rolling(quantity, component: component, today: today, calendar: calendar) else { return nil }
            return DatedQuestion(remainder: match.remainder, range: range, rolling: (quantity, component))
        }

        if let match = match(#"\b(?:(?:in|during|over|for)\s+)?(?:the\s+)?(last|previous|this)\s+(week|month|year)\b"#, in: text) {
            let current = match.captures[0] == "this"
            let period: Calendar.Component = switch match.captures[1] {
            case "week": .weekOfYear
            case "month": .month
            default: .year
            }
            guard let interval = calendar.dateInterval(of: period, for: end) else { return nil }
            if current, let next = calendar.date(byAdding: .day, value: 1, to: end) {
                return DatedQuestion(remainder: match.remainder,
                                     range: .init(start: interval.start, end: calendar.startOfDay(for: next)))
            }
            let previous = interval.start.addingTimeInterval(-1)
            guard let previousPeriod = calendar.dateInterval(of: period, for: previous) else { return nil }
            return DatedQuestion(remainder: match.remainder, range: .init(start: previousPeriod.start, end: interval.start))
        }

        if let match = match(#"\b(?:(?:on|during)\s+)?(yesterday|today)\b"#, in: text) {
            let offset = match.captures[0] == "yesterday" ? -1 : 0
            guard let first = calendar.date(byAdding: .day, value: offset, to: end),
                  let last = calendar.date(byAdding: .day, value: offset + 1, to: end) else { return nil }
            return DatedQuestion(remainder: match.remainder,
                                 range: .init(start: calendar.startOfDay(for: first), end: calendar.startOfDay(for: last)))
        }

        if let match = match(#"\b(?:(?:in|over|of|for)\s+)?all(?:\s+|-)time\b"#, in: text) {
            return DatedQuestion(remainder: match.remainder, range: nil, allTime: true)
        }
        return DatedQuestion(remainder: text, range: nil)
    }

    private static func match(_ pattern: String, in text: String) -> (captures: [String], remainder: String)? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let result = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(result.range, in: text) else { return nil }
        let captures = (1..<result.numberOfRanges).compactMap { index in
            Range(result.range(at: index), in: text).map { String(text[$0]) }
        }
        return (captures, String(text[..<whole.lowerBound]) + " " + String(text[whole.upperBound...]))
    }

    private static func date(_ iso: String, calendar: Calendar) -> Date? {
        let fields = iso.split(separator: "-").compactMap { Int($0) }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard fields.count == 3, fields[0] > 0,
              let instant = gregorian.date(from: DateComponents(year: fields[0], month: fields[1], day: fields[2], hour: 12)) else { return nil }
        let valid = gregorian.dateComponents([.year, .month, .day], from: instant)
        guard valid.year == fields[0], valid.month == fields[1], valid.day == fields[2] else { return nil }
        return calendar.startOfDay(for: instant)
    }

    private static func rolling(
        _ quantity: Int, component: Calendar.Component, today: Date, calendar: Calendar
    ) -> StatisticsDateRange? {
        // Bound the arithmetic so malformed input can't overflow a calendar component.
        guard (1...10_000).contains(quantity),
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: today)),
              let first = calendar.date(byAdding: component, value: -quantity, to: tomorrow) else { return nil }
        return .init(start: calendar.startOfDay(for: first), end: calendar.startOfDay(for: tomorrow))
    }

    private static func component(_ unit: String) -> Calendar.Component? {
        switch unit {
        case "day", "days": .day
        case "week", "weeks": .weekOfYear
        case "month", "months": .month
        case "year", "years": .year
        default: nil
        }
    }

    private static let smallNumbers = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19
    ]
    private static let tens = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]

    private static func integer(_ text: String) -> Int? {
        if let direct = Int(text) { return direct }
        let tokens = words(text)
        guard let first = tokens.first else { return nil }
        if tokens.count == 1 { return smallNumbers[first] ?? tens[first] }
        guard tokens.count == 2, let base = tens[first],
              let digit = smallNumbers[tokens[1]], digit < 10 else { return nil }
        return base + digit
    }
}
