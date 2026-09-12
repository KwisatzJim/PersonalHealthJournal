import Foundation

enum AIRequestPurpose: String, Codable, Equatable {
    case historicalNoteImport
}

struct HistoricalNoteAIPayload: Codable, Equatable {
    let date: String
    let originalNote: String
    let allowedSymptomNames: [String]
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
    let historicalNote: HistoricalNoteAIPayload

    var privacyDisclosure: AIPrivacyDisclosure {
        AIPrivacyDisclosure(
            included: ["Historical note date", "Original journal text", "Allowed symptom names"],
            excluded: ["Other journal records", "Medication records", "Reports"],
            journalTextIncluded: true,
            rawAppleHealthIncluded: false
        )
    }

    var privacyPreview: String {
        """
        PURPOSE
        Structure one historical note

        DATE
        \(historicalNote.date)

        ORIGINAL NOTE
        \(historicalNote.originalNote)

        ALLOWED SYMPTOMS
        \(historicalNote.allowedSymptomNames.joined(separator: ", "))

        NOT INCLUDED
        Other journal records, medication records, reports, or raw Apple Health measurements

        TASK
        Propose only symptoms explicitly stated in the note. Do not diagnose or infer causes. Mark ambiguous severity as uncertain.
        """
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
            historicalNote: HistoricalNoteAIPayload(
                date: formatter.string(from: date),
                originalNote: originalNote,
                allowedSymptomNames: allowedSymptomNames
            )
        )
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
        guard request.draft.purpose == .historicalNoteImport else {
            throw AIServiceError.unsupportedPurpose
        }

        let payload = request.draft.historicalNote
        return AIServiceResponse(
            requestID: request.draft.id,
            historicalProposals: Self.proposals(
                for: payload.originalNote,
                supportedSymptoms: payload.allowedSymptomNames
            )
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
