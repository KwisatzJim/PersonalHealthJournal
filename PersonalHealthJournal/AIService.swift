import Foundation

enum AIRequestPurpose: String, Codable, Equatable {
    case historicalNoteImport
    case aggregateAnalysis
    case askAboutData
    case reportNarrative
}

struct HistoricalNoteAIPayload: Codable, Equatable {
    let date: String
    let originalNote: String
    let allowedSymptomNames: [String]
}

struct AIAggregateValue: Codable, Equatable, Identifiable {
    let section: String
    let label: String
    let value: String
    let sampleSize: Int?
    let source: String

    var id: String { "\(section)-\(label)-\(source)" }
}

struct AIAnalysisPayload: Codable, Equatable {
    let period: String
    let focus: String
    let question: String?
    let aggregates: [AIAggregateValue]

    init(period: String, focus: String, question: String? = nil, aggregates: [AIAggregateValue]) {
        self.period = period
        self.focus = focus
        self.question = question
        self.aggregates = aggregates
    }
}

enum AIRequestContent: Equatable {
    case historicalNote(HistoricalNoteAIPayload)
    case analysis(AIAnalysisPayload)
}

struct AIPrivacyDisclosure: Equatable {
    let included: [String]
    let excluded: [String]
    let journalTextIncluded: Bool
    let rawAppleHealthIncluded: Bool
}

struct AIRequestDraft: Equatable {
    let id: UUID
    let purpose: AIRequestPurpose
    let content: AIRequestContent

    var historicalNote: HistoricalNoteAIPayload? {
        guard case let .historicalNote(payload) = content else { return nil }
        return payload
    }

    var analysis: AIAnalysisPayload? {
        guard case let .analysis(payload) = content else { return nil }
        return payload
    }

    var systemInstructions: String? {
        purpose == .aggregateAnalysis || purpose == .askAboutData || purpose == .reportNarrative
            ? AIMedicalGuardrails.systemInstructions
            : nil
    }

    var privacyDisclosure: AIPrivacyDisclosure {
        switch content {
        case .historicalNote:
            AIPrivacyDisclosure(
                included: ["Historical note date", "Original journal text", "Allowed symptom names"],
                excluded: ["Other journal records", "Medication records", "Reports"],
                journalTextIncluded: true,
                rawAppleHealthIncluded: false
            )
        case let .analysis(payload):
            AIPrivacyDisclosure(
                included: Array(Set(payload.aggregates.map(\.section))).sorted(),
                excluded: ["Journal text", "Individual health records", "Raw Apple Health measurements"],
                journalTextIncluded: false,
                rawAppleHealthIncluded: false
            )
        }
    }

    var privacyPreview: String {
        switch content {
        case let .historicalNote(payload):
            """
            PURPOSE
            Structure one historical note

            DATE
            \(payload.date)

            ORIGINAL NOTE
            \(payload.originalNote)

            ALLOWED SYMPTOMS
            \(payload.allowedSymptomNames.joined(separator: ", "))

            NOT INCLUDED
            Other journal records, medication records, reports, or raw Apple Health measurements

            TASK
            Propose only symptoms explicitly stated in the note. Do not diagnose or infer causes. Mark ambiguous severity as uncertain.
            """
        case let .analysis(payload):
            ([
                "PURPOSE", payload.question == nil
                    ? "Interpret locally calculated health summaries"
                    : "Answer a question using selected, locally calculated health summaries",
                "", "SYSTEM INSTRUCTIONS", AIMedicalGuardrails.systemInstructions,
                "", "QUESTION", payload.question ?? "No question supplied",
                "", "PERIOD", payload.period,
                "", "FOCUS", payload.focus,
                "", "LOCAL AGGREGATES"
            ] + payload.aggregates.map { aggregate in
                let sample = aggregate.sampleSize.map { " · n=\($0)" } ?? ""
                return "[\(aggregate.source)] \(aggregate.section) — \(aggregate.label): \(aggregate.value)\(sample)"
            } + [
                "", "NOT INCLUDED",
                "Journal text, individual health records, or raw Apple Health measurements"
            ]).joined(separator: "\n")
        }
    }
}

struct ApprovedAIRequest: Equatable {
    let draft: AIRequestDraft
    let approvedAt: Date

    fileprivate init(draft: AIRequestDraft, approvedAt: Date) {
        self.draft = draft
        self.approvedAt = approvedAt
    }
}

enum AIRequestBuilder {
    static func historicalNoteImport(
        date: Date,
        originalNote: String,
        allowedSymptomNames: [String],
        calendar: Calendar = .autoupdatingCurrent
    ) -> AIRequestDraft {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        return AIRequestDraft(
            id: UUID(),
            purpose: .historicalNoteImport,
            content: .historicalNote(HistoricalNoteAIPayload(
                date: formatter.string(from: date),
                originalNote: originalNote,
                allowedSymptomNames: allowedSymptomNames
            ))
        )
    }

    static func aggregateAnalysis(payload: AIAnalysisPayload) -> AIRequestDraft {
        AIRequestDraft(id: UUID(), purpose: .aggregateAnalysis, content: .analysis(payload))
    }

    static func askAboutData(payload: AIAnalysisPayload) -> AIRequestDraft {
        AIRequestDraft(id: UUID(), purpose: .askAboutData, content: .analysis(payload))
    }

    static func reportNarrative(payload: AIAnalysisPayload) -> AIRequestDraft {
        AIRequestDraft(id: UUID(), purpose: .reportNarrative, content: .analysis(payload))
    }
}

enum AIRequestApproval {
    static func approve(_ draft: AIRequestDraft, at date: Date = .now) -> ApprovedAIRequest {
        ApprovedAIRequest(draft: draft, approvedAt: date)
    }
}

struct HistoricalAIProposal: Identifiable, Equatable {
    let id = UUID()
    let symptomName: String
    var severity: Int
    let isUncertain: Bool
    var isIncluded = true
}

struct AIServiceResponse: Equatable {
    let requestID: UUID
    let historicalProposals: [HistoricalAIProposal]
    let analysisText: String?
}

protocol AIService {
    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse
}

enum AIServiceError: LocalizedError {
    case unsupportedPurpose

    var errorDescription: String? {
        switch self {
        case .unsupportedPurpose:
            "This AI request type is not supported."
        }
    }
}

/// A local Phase 35 implementation used to exercise the service boundary safely.
/// It receives only a user-approved request and has no persistence or HealthKit access.
struct LocalHistoricalImportAIService: AIService {
    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
        guard request.draft.purpose == .historicalNoteImport,
              let payload = request.draft.historicalNote else {
            throw AIServiceError.unsupportedPurpose
        }
        return AIServiceResponse(
            requestID: request.draft.id,
            historicalProposals: Self.proposals(
                for: payload.originalNote,
                supportedSymptoms: payload.allowedSymptomNames
            ),
            analysisText: nil
        )
    }

    private static func proposals(
        for note: String,
        supportedSymptoms: [String]
    ) -> [HistoricalAIProposal] {
        let lowered = note.lowercased()
        return supportedSymptoms.compactMap { name in
            let symptom = name.lowercased()
            guard lowered.range(of: symptom, options: [.caseInsensitive, .diacriticInsensitive]) != nil,
                  !containsNegatedMention(of: symptom, in: lowered) else { return nil }

            let severity = explicitSeverity(near: symptom, in: lowered)
            return HistoricalAIProposal(
                symptomName: name,
                severity: severity ?? 2,
                isUncertain: severity == nil
            )
        }
    }

    private static func containsNegatedMention(of symptom: String, in note: String) -> Bool {
        ["no \(symptom)", "without \(symptom)", "didn't have \(symptom)", "did not have \(symptom)"].contains {
            note.contains($0)
        }
    }

    private static func explicitSeverity(near symptom: String, in note: String) -> Int? {
        guard let range = note.range(of: symptom) else { return nil }
        let start = note.index(range.lowerBound, offsetBy: -16, limitedBy: note.startIndex) ?? note.startIndex
        let end = note.index(range.upperBound, offsetBy: 16, limitedBy: note.endIndex) ?? note.endIndex
        let prefix = note[start..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = note[range.upperBound..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        for (word, value) in [("severe", 3), ("moderate", 2), ("mild", 1)] {
            if prefix.hasSuffix(word)
                || suffix.hasPrefix(word)
                || suffix.hasPrefix("was \(word)")
                || suffix.hasPrefix("felt \(word)")
                || suffix.hasPrefix(": \(word)")
                || suffix.hasPrefix("- \(word)") {
                return value
            }
        }
        return nil
    }
}
