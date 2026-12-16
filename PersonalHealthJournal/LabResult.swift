import CoreFoundation
import Foundation

/// A display-only projection of a HealthKit laboratory Observation.
struct LabResult: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let value: String
    let source: String
    let dateText: String
    /// The source calendar day encoded at UTC midnight, not an event timestamp.
    let date: Date?
    let referenceRanges: [String]
    let status: String

    func isInDateRange(_ range: StatisticsDateRange, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard let date else { return false }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        func sourceDay(_ boundary: Date) -> Date? {
            Self.utcCalendar.date(from: local.dateComponents([.year, .month, .day], from: boundary))
        }
        guard let start = sourceDay(range.start), let end = sourceDay(range.end) else { return false }
        return date >= start && date < end
    }

    static func decode(
        data: Data, source: String, sourceID: String, resourceID: String, fallbackName: String
    ) -> [LabResult] {
        let json = NumberPreservingJSON(data)
        guard let object = json.object, object["resourceType"] as? String == "Observation",
              let status = text(object["status"]), displayableStatuses.contains(status),
              isSafeToDisplay(object),
              let resourceID = text(resourceID) ?? text(object["id"]) else { return [] }
        let parentName = concept(object["code"]) ?? text(fallbackName) ?? "Lab result"
        let source = text(source) ?? "Apple Health"
        let timing = timing(of: object)
        let recordID = stableKey([sourceID, "Observation", resourceID])
        var results: [LabResult] = []
        func append(_ result: Object, id: String, name: String) {
            guard let value = resultValue(result, json: json) else { return }
            let ranges: [String]
            if let supplied = result["referenceRange"] {
                // Neither a missing bound nor an unreadable qualifier can be
                // assumed to mean an open-ended, universally applicable range.
                let unavailable = "Unable to display · Check the original record"
                ranges = (supplied as? [Any])?.map { entry in
                    guard let range = entry as? Object else { return unavailable }
                    return referenceRange(range, json: json) ?? unavailable
                } ?? [unavailable]
            } else {
                ranges = []
            }
            results.append(LabResult(
                id: id, name: name, value: value, source: source, dateText: timing.text,
                date: timing.day, referenceRanges: ranges, status: status
            ))
        }
        append(object, id: recordID, name: parentName)

        var occurrences: [String: Int] = [:]
        for (index, component) in (object["component"] as? [Any] ?? []).enumerated() {
            guard let component = component as? Object, isSafeToDisplay(component) else { continue }
            let componentName = concept(component["code"]) ?? "Component \(index + 1)"
            let componentKey = identity(of: component, fallback: componentName)
            let occurrence = occurrences[componentKey, default: 0]
            occurrences[componentKey] = occurrence + 1
            let id = stableKey([recordID, "component", componentKey, String(occurrence)])
            append(component, id: id, name: parentName + " · " + componentName)
        }
        return results
    }

    private typealias Object = [String: Any]

    // Status is a FHIR modifier. Never present records marked cancelled or entered in error.
    private static let displayableStatuses: Set<String> = [
        "registered", "preliminary", "final", "amended", "corrected", "unknown"
    ]

    private static func isSafeToDisplay(_ object: Object) -> Bool {
        let unknownExtensions = object["modifierExtension"].map { ($0 as? [Any])?.isEmpty != true } ?? false
        return !unknownExtensions && object["implicitRules"] == nil
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func concept(_ value: Any?) -> String? {
        guard let concept = value as? Object else { return nil }
        let codings = concept["coding"] as? [Object] ?? []
        return text(concept["text"])
            ?? codings.lazy.compactMap { text($0["display"]) }.first
            ?? codings.lazy.compactMap { text($0["code"]) }.first
    }

    private static func stableKey(_ segments: [String]) -> String {
        segments.map { "\($0.utf8.count):\($0)" }.joined()
    }

    private static func identity(of component: Object, fallback: String) -> String {
        if let id = text(component["id"]) { return stableKey(["id", id]) }
        let concept = component["code"] as? Object
        let codings = concept?["coding"] as? [Object] ?? []
        let keys = codings.compactMap { coding -> String? in
            guard let code = text(coding["code"]) else { return nil }
            return stableKey([text(coding["system"]) ?? "", code])
        }
        return keys.isEmpty ? stableKey(["name", fallback]) : stableKey(["code"] + keys.sorted())
    }

    private static func resultValue(_ object: Object, json: NumberPreservingJSON) -> String? {
        let choices = object.keys.filter {
            $0.hasPrefix("value") && $0.dropFirst(5).first?.isUppercase == true
        }
        guard choices.count == 1, object["dataAbsentReason"] == nil else { return nil }
        if let value = object["valueQuantity"] { return quantity(value, json: json) }
        if let value = object["valueCodeableConcept"] { return concept(value) }
        if let value = object["valueString"] { return text(value) }
        if let value = object["valueInteger"] { return json.number(value, integer: true) }
        if let value = object["valueRange"] { return interval(value, json: json) }
        if let value = object["valueRatio"] as? Object,
           let numerator = quantity(value["numerator"], json: json),
           let denominator = quantity(value["denominator"], json: json) {
            return numerator + " / " + denominator
        }
        if let value = object["valueBoolean"] as? NSNumber,
           CFGetTypeID(value) == CFBooleanGetTypeID() {
            return value.boolValue ? "true" : "false"
        }
        return nil
    }

    private static func quantity(_ value: Any?, json: NumberPreservingJSON) -> String? {
        guard let quantity = value as? Object, isSafeToDisplay(quantity),
              let number = json.number(quantity["value"]),
              ["comparator", "unit", "code"].allSatisfy({ quantity[$0] == nil || quantity[$0] is String })
        else { return nil }
        let comparator = text(quantity["comparator"])
        if let comparator, !["<", "<=", ">=", ">"].contains(comparator) { return nil }
        let unit = text(quantity["unit"]) ?? text(quantity["code"])
        return [comparator, number, unit].compactMap { $0 }.joined(separator: " ")
    }

    private static func interval(_ value: Any?, json: NumberPreservingJSON) -> String? {
        guard let range = value as? Object, isSafeToDisplay(range) else { return nil }
        let low = quantity(range["low"], json: json)
        let high = quantity(range["high"], json: json)
        guard range["low"] == nil || low != nil, range["high"] == nil || high != nil else { return nil }
        switch (low, high) {
        case let (low?, high?): return low + " – " + high
        case let (low?, nil): return "Low " + low
        case let (nil, high?): return "High " + high
        case (nil, nil): return nil
        }
    }

    private static func referenceRange(_ range: Object, json: NumberPreservingJSON) -> String? {
        guard isSafeToDisplay(range) else { return nil }
        let limits = interval(range, json: json)
        let description = text(range["text"])
        let kind = concept(range["type"]) ?? concept(range["meaning"])
        let targets = range["appliesTo"] as? [Any]
        let population = (targets ?? []).compactMap(concept)
        let age = interval(range["age"], json: json).map { "Age " + $0 }
        guard limits != nil || description != nil,
              limits != nil || (range["low"] == nil && range["high"] == nil),
              range["age"] == nil || age != nil,
              range["appliesTo"] == nil || targets?.count == population.count,
              (range["type"] == nil && range["meaning"] == nil) || kind != nil,
              range["text"] == nil || description != nil else { return nil }
        return ([limits, description, kind].compactMap { $0 } + population + [age].compactMap { $0 })
            .joined(separator: " · ")
    }

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private struct Timing {
        let text: String
        let day: Date?
    }

    private static func timing(of object: Object) -> Timing {
        let observed = timing(date: object["effectiveDateTime"] ?? object["effectiveInstant"],
                              period: object["effectivePeriod"], label: "Observed")
        if let reference = (object["specimen"] as? Object)?["reference"] as? String,
           reference.hasPrefix("#"), reference.count > 1 {
            let contained = object["contained"] as? [Object] ?? []
            let matching = contained.filter {
                $0["resourceType"] as? String == "Specimen" && $0["id"] as? String == String(reference.dropFirst())
            }
            if matching.count == 1, let specimen = matching.first, isSafeToDisplay(specimen),
               specimen["status"] == nil || ["available", "unavailable", "unsatisfactory"].contains(text(specimen["status"]) ?? ""),
               let collection = specimen["collection"] as? Object, isSafeToDisplay(collection),
               let collected = timing(date: collection["collectedDateTime"], period: collection["collectedPeriod"],
                                      label: "Collected") {
                if collected.day == nil, let observed, observed.day != nil {
                    return Timing(text: "\(collected.text) · \(observed.text)", day: observed.day)
                }
                return collected
            }
        }
        if let observed { return observed }
        if let issued = fhirDate(object["issued"]) {
            return Timing(text: "Issued \(issued.text) · Collection date unavailable", day: nil)
        }
        return Timing(text: "Collection date unavailable", day: nil)
    }

    private static func timing(date: Any?, period: Any?, label: String) -> Timing? {
        if let date = fhirDate(date) {
            return Timing(text: "\(label) \(date.text)", day: date.day)
        }
        guard let period = period as? Object, isSafeToDisplay(period) else { return nil }
        let start = fhirDate(period["start"])
        let end = fhirDate(period["end"])
        switch (start, end) {
        case let (start?, end?): return Timing(text: "\(label) \(start.text) to \(end.text)", day: start.day)
        case let (start?, nil): return Timing(text: "\(label) from \(start.text)", day: start.day)
        case let (nil, end?): return Timing(text: "\(label) through \(end.text)", day: nil)
        case (nil, nil): return nil
        }
    }

    private static let datePattern = try! NSRegularExpression(
        pattern: #"^[0-9]{4}(?:-(?:0[1-9]|1[0-2])(?:-(?:0[1-9]|[12][0-9]|3[01])(?:T(?:[01][0-9]|2[0-3]):[0-5][0-9]:(?:[0-5][0-9]|60)(?:\.[0-9]+)?(?:Z|[+-](?:0[0-9]|1[0-3]):[0-5][0-9]|[+-]14:00))?)?)?$"#
    )

    private static func fhirDate(_ value: Any?) -> Timing? {
        guard let raw = text(value), datePattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil,
              let year = Int(raw.prefix(4)), year > 0 else { return nil }
        guard raw.count >= 10 else { return Timing(text: raw, day: nil) }
        let fields = raw.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard fields.count == 3 else { return nil }
        let components = DateComponents(year: year, month: fields[1], day: fields[2])
        let calendar = utcCalendar
        guard let date = calendar.date(from: components) else { return nil }
        let resolved = calendar.dateComponents([.year, .month, .day], from: date)
        guard resolved.year == year, resolved.month == fields[1], resolved.day == fields[2] else { return nil }
        return Timing(text: raw, day: date)
    }
}

/// Foundation normally converts JSON numbers to binary or decimal number objects,
/// losing the precision implied by trailing zeroes. Keep numeric tokens as text.
private struct NumberPreservingJSON {
    let object: [String: Any]?
    private let numberTag: String

    init(_ data: Data) {
        let numberTag = UUID().uuidString
        self.numberTag = numberTag
        let bytes = Array(data)
        let wrappedNumberStart = Array("{\"\(numberTag)\":\"".utf8)
        let wrappedNumberEnd = Array("\"}".utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        var insideString = false
        var escaped = false
        while index < bytes.count {
            let byte = bytes[index]
            if insideString {
                if escaped {
                    escaped = false
                } else if byte == 92 {
                    escaped = true
                } else if byte == 34 {
                    insideString = false
                }
            } else if byte == 34 {
                insideString = true
            } else if byte == 45 || (48...57).contains(byte) {
                let start = index
                index += 1
                while index < bytes.count && Self.numberBytes.contains(bytes[index]) { index += 1 }
                let token = bytes[start..<index]
                let lexeme = String(decoding: token, as: UTF8.self)
                guard Self.matches(Self.numericPattern, lexeme) else { object = nil; return }
                output.append(contentsOf: wrappedNumberStart)
                output.append(contentsOf: token)
                output.append(contentsOf: wrappedNumberEnd)
                continue
            }
            output.append(byte)
            index += 1
        }
        object = (try? JSONSerialization.jsonObject(with: Data(output))) as? [String: Any]
    }

    func number(_ value: Any?, integer: Bool = false) -> String? {
        guard let wrapped = value as? [String: Any], wrapped.count == 1,
              let value = wrapped[numberTag] as? String else { return nil }
        if integer && !Self.matches(Self.integerPattern, value) { return nil }
        return value
    }

    private static let numberBytes = Set("-+0123456789.eE".utf8)
    private static let numericPattern = try! NSRegularExpression(pattern: #"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$"#)
    private static let integerPattern = try! NSRegularExpression(pattern: #"^-?(?:0|[1-9][0-9]*)$"#)

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
