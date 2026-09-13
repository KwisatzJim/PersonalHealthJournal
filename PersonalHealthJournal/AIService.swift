import Foundation
import Network
#if canImport(FoundationModels)
import FoundationModels
#endif

enum AITier: String, Codable, Equatable {
    case journalOnly
    case onDeviceApple
    case privateCloudCompute
    case chatGPT

    var label: String {
        switch self {
        case .journalOnly: "Local journal analysis"
        case .onDeviceApple: "On-device Apple Intelligence"
        case .privateCloudCompute: "Apple Private Cloud Compute"
        case .chatGPT: "ChatGPT"
        }
    }
}

enum AIAnalysisLevel: Equatable {
    /// Keeps data in the app or Apple's model environment. It never silently selects ChatGPT.
    case automatic
    case appleOnly
    case deeperChatGPT
}

struct AIProviderAvailability: Equatable {
    let onDeviceApple: Bool
    let privateCloudCompute: Bool
    let chatGPT: Bool
    let network: Bool
    let onDeviceAppleExplanation: String?

    init(
        onDeviceApple: Bool,
        privateCloudCompute: Bool,
        chatGPT: Bool,
        network: Bool,
        onDeviceAppleExplanation: String? = nil
    ) {
        self.onDeviceApple = onDeviceApple
        self.privateCloudCompute = privateCloudCompute
        self.chatGPT = chatGPT
        self.network = network
        self.onDeviceAppleExplanation = onDeviceAppleExplanation
    }

    static var current: AIProviderAvailability {
        let appleStatus = AppleFoundationModelAIService.currentStatus
        return AIProviderAvailability(
            onDeviceApple: appleStatus.isAvailable,
            // Xcode 26.6 / iOS 26.5 has no public PrivateCloudComputeLanguageModel API.
            privateCloudCompute: false,
            // This checkout has no ChatGPT client or credential store yet.
            chatGPT: false,
            network: AINetworkMonitor.shared.isConnected,
            onDeviceAppleExplanation: appleStatus.explanation
        )
    }
}

/// Keeps provider routing aware of connectivity without inspecting or logging requests.
final class AINetworkMonitor: @unchecked Sendable {
    static let shared = AINetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "PersonalHealthJournal.AINetworkMonitor")
    private let lock = NSLock()
    private var connected = false

    var isConnected: Bool {
        lock.withLock { connected }
    }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.connected = path.status == .satisfied }
        }
        monitor.start(queue: queue)
    }
}

struct AIRoutingDecision: Equatable {
    let tier: AITier
    let reason: String
}

enum AIModelRouter {
    // These rows are concise aggregates, not raw journal or HealthKit records.
    // Sixty accommodates a normal 30-day Overall analysis without forcing it
    // away from the on-device model.
    static let practicalOnDeviceAggregateLimit = 60

    static func selectTier(
        for request: ApprovedAIRequest,
        availability: AIProviderAvailability,
        analysisLevel: AIAnalysisLevel = .automatic
    ) throws -> AIRoutingDecision {
        if analysisLevel == .deeperChatGPT {
            guard availability.chatGPT, availability.network else {
                throw AIServiceError.requestedProviderUnavailable
            }
            return AIRoutingDecision(tier: .chatGPT, reason: "The user explicitly requested deeper ChatGPT analysis.")
        }

        guard request.draft.purpose != .historicalNoteImport else {
            return AIRoutingDecision(tier: .journalOnly, reason: "Historical import keeps its reviewed local extraction behavior.")
        }

        if request.draft.purpose == .askAboutData,
           let question = request.draft.analysis?.question,
           isExactDateQuestion(question) {
            return AIRoutingDecision(
                tier: .journalOnly,
                reason: "Exact-date questions are answered directly from locally retrieved records."
            )
        }

        let aggregateCount = (request.draft.analysis?.aggregates.count ?? 0)
            + (request.draft.analysis?.relevantJournalExcerpts.count ?? 0)
        if aggregateCount <= practicalOnDeviceAggregateLimit, availability.onDeviceApple {
            return AIRoutingDecision(tier: .onDeviceApple, reason: "The request fits the practical on-device context limit.")
        }
        if availability.privateCloudCompute, availability.network {
            return AIRoutingDecision(tier: .privateCloudCompute, reason: "The request is too large for the on-device policy.")
        }

        // Automatic routing deliberately stays local rather than crossing into ChatGPT.
        let appleExplanation = availability.onDeviceAppleExplanation ?? "No eligible Apple model is available."
        return AIRoutingDecision(tier: .journalOnly, reason: "\(appleExplanation) Local journal analysis was used instead.")
    }

    static func isExactDateQuestion(_ question: String) -> Bool {
        let normalized = question.lowercased()
        return normalized.contains("when did")
            || normalized.contains("which day")
            || normalized.contains("what day")
            || normalized.contains("what date")
    }
}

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

struct AIJournalExcerpt: Codable, Equatable, Identifiable {
    let id: UUID
    let date: Date
    let category: String
    let text: String
}

struct AIAnalysisPayload: Codable, Equatable {
    let period: String
    let focus: String
    let question: String?
    let aggregates: [AIAggregateValue]
    let relevantJournalExcerpts: [AIJournalExcerpt]

    init(
        period: String,
        focus: String,
        question: String? = nil,
        aggregates: [AIAggregateValue],
        relevantJournalExcerpts: [AIJournalExcerpt] = []
    ) {
        self.period = period
        self.focus = focus
        self.question = question
        self.aggregates = aggregates
        self.relevantJournalExcerpts = relevantJournalExcerpts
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
            return AIPrivacyDisclosure(
                included: ["Historical note date", "Original journal text", "Allowed symptom names"],
                excluded: ["Other journal records", "Medication records", "Reports"],
                journalTextIncluded: true,
                rawAppleHealthIncluded: false
            )
        case let .analysis(payload):
            let includesJournalText = !payload.relevantJournalExcerpts.isEmpty
            return AIPrivacyDisclosure(
                included: Array(Set(
                    payload.aggregates.map(\.section)
                        + (includesJournalText ? ["Relevant journal excerpts"] : [])
                )).sorted(),
                excluded: (includesJournalText ? [] : ["Journal text"])
                    + ["Unselected journal records", "Individual health records", "Raw Apple Health measurements"],
                journalTextIncluded: includesJournalText,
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
            } + (payload.relevantJournalExcerpts.isEmpty ? [] : [
                "", "RELEVANT JOURNAL EXCERPTS (selected locally)"
            ]) + payload.relevantJournalExcerpts.map { excerpt in
                "[\(excerpt.date.formatted(date: .abbreviated, time: .omitted))] \(excerpt.category): \(excerpt.text)"
            } + (payload.question == nil ? [] : [
                "", "ANSWER REQUIREMENT",
                "If the question asks when or which days something occurred, list every supported date from the supplied excerpts. Do not replace dates with only a count."
            ]) + [
                "", "NOT INCLUDED",
                payload.relevantJournalExcerpts.isEmpty
                    ? "Journal text, individual health records, or raw Apple Health measurements"
                    : "Unselected journal records, individual health records, or raw Apple Health measurements"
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
    var tier: AITier = .journalOnly
    var presentation: AIAnalysisPresentation? = nil
    var providerNote: String? = nil
}

struct AIAnalysisPresentation: Equatable {
    let summary: String
    let keyFindings: [String]
    let dataUsed: [String]
    let limitations: [String]
}

protocol AIService {
    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse
}

enum AIServiceError: LocalizedError {
    case unsupportedPurpose
    case requestedProviderUnavailable
    case providerUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedPurpose:
            "This AI request type is not supported."
        case .requestedProviderUnavailable:
            "The requested AI provider is not configured or currently available. No information was sent."
        case .providerUnavailable:
            "The selected AI provider is not currently available."
        }
    }
}

/// Central entry point for model selection. Views ask for an operation; they do not choose a provider.
struct RoutedAIService: AIService {
    let availability: AIProviderAvailability
    var analysisLevel: AIAnalysisLevel = .automatic

    init(availability: AIProviderAvailability = .current, analysisLevel: AIAnalysisLevel = .automatic) {
        self.availability = availability
        self.analysisLevel = analysisLevel
    }

    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
        let decision = try AIModelRouter.selectTier(
            for: request,
            availability: availability,
            analysisLevel: analysisLevel
        )

        switch decision.tier {
        case .journalOnly:
            var response = try await localService(for: request).respond(to: request)
            response.providerNote = decision.reason
            return response
        case .onDeviceApple:
            do {
                return try await AppleFoundationModelAIService().respond(to: request)
            } catch {
                // Foundation Models failure must not break the journal or trigger a cloud transfer.
                var response = try await localService(for: request).respond(to: request)
                response.providerNote = "Apple Intelligence could not complete this request. Local journal analysis was used instead; no cloud provider was contacted."
                return response
            }
        case .privateCloudCompute, .chatGPT:
            // These adapters are intentionally not fabricated when their APIs/clients are absent.
            throw AIServiceError.providerUnavailable
        }
    }

    private func localService(for request: ApprovedAIRequest) -> any AIService {
        switch request.draft.purpose {
        case .historicalNoteImport:
            LocalHistoricalImportAIService()
        case .aggregateAnalysis, .askAboutData:
            LocalAggregateAnalysisAIService()
        case .reportNarrative:
            LocalReportNarrativeAIService()
        }
    }
}

struct AppleFoundationModelAIService: AIService {
    struct Status: Equatable {
        let isAvailable: Bool
        let explanation: String?
    }

    static var currentStatus: Status {
#if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return Status(isAvailable: true, explanation: nil)
            case .unavailable(.deviceNotEligible):
                return Status(isAvailable: false, explanation: "Apple Intelligence is not supported on this device.")
            case .unavailable(.appleIntelligenceNotEnabled):
                return Status(isAvailable: false, explanation: "Apple Intelligence is turned off in Settings.")
            case .unavailable(.modelNotReady):
                return Status(isAvailable: false, explanation: "The Apple Intelligence model is not ready yet.")
            case .unavailable:
                return Status(isAvailable: false, explanation: "Apple Intelligence is currently unavailable.")
            }
        }
#endif
        return Status(isAvailable: false, explanation: "On-device Apple Intelligence requires iOS 26 or later.")
    }

    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
        guard request.draft.purpose == .aggregateAnalysis
                || request.draft.purpose == .askAboutData
                || request.draft.purpose == .reportNarrative,
              request.draft.analysis != nil else {
            throw AIServiceError.unsupportedPurpose
        }

#if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.isAvailable else { throw AIServiceError.providerUnavailable }
            let session = LanguageModelSession(
                model: model,
                instructions: request.draft.systemInstructions ?? "Summarize only the supplied information."
            )
            let response = try await session.respond(to: request.draft.privacyPreview)
            return AIServiceResponse(
                requestID: request.draft.id,
                historicalProposals: [],
                analysisText: response.content,
                tier: .onDeviceApple,
                presentation: AIAnalysisPresentation(
                    summary: response.content,
                    keyFindings: Self.journalEvidence(for: request),
                    dataUsed: Self.dataUsed(for: request),
                    limitations: Self.limitations
                )
            )
        }
#endif
        throw AIServiceError.providerUnavailable
    }

    private static func dataUsed(for request: ApprovedAIRequest) -> [String] {
        guard let payload = request.draft.analysis else { return [] }
        return Array(Set(payload.aggregates.map { "\($0.section) — \($0.source)" })).sorted()
    }

    private static func journalEvidence(for request: ApprovedAIRequest) -> [String] {
        request.draft.analysis?.relevantJournalExcerpts.map {
            "\($0.date.formatted(date: .abbreviated, time: .omitted)) — \($0.category): \($0.text)"
        } ?? []
    }

    private static let limitations = [
        "AI interpretation is not a diagnosis and cannot establish cause.",
        "Missing entries are unknown rather than normal findings.",
        "Medication decisions should be discussed with a clinician."
    ]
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
