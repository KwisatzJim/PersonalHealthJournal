import Foundation
import Network
import OSLog
#if canImport(FoundationModels)
import FoundationModels
#endif

enum AITier: String, Codable, Equatable, Hashable {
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
    /// Keeps the request inside the app, even when Apple Intelligence is available.
    case localOnly
    case deeperChatGPT
}

enum AIProcessingPreference: String, CaseIterable, Identifiable {
    case automatic
    case localOnly

    var id: Self { self }

    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .localOnly: "Local Only"
        }
    }

    var analysisLevel: AIAnalysisLevel {
        switch self {
        case .automatic: .automatic
        case .localOnly: .localOnly
        }
    }
}

struct AIProviderAvailability: Equatable {
    let onDeviceApple: Bool
    let privateCloudCompute: Bool
    let chatGPT: Bool
    let network: Bool
    let onDeviceAppleExplanation: String?
    let privateCloudComputeExplanation: String?

    init(
        onDeviceApple: Bool,
        privateCloudCompute: Bool,
        chatGPT: Bool,
        network: Bool,
        onDeviceAppleExplanation: String? = nil,
        privateCloudComputeExplanation: String? = nil
    ) {
        self.onDeviceApple = onDeviceApple
        self.privateCloudCompute = privateCloudCompute
        self.chatGPT = chatGPT
        self.network = network
        self.onDeviceAppleExplanation = onDeviceAppleExplanation
        self.privateCloudComputeExplanation = privateCloudComputeExplanation
    }

    static var current: AIProviderAvailability {
        let appleStatus = AppleFoundationModelAIService.currentStatus
        return AIProviderAvailability(
            onDeviceApple: appleStatus.isAvailable,
            // Xcode 27 includes PrivateCloudComputeLanguageModel, but this app does not have
            // Apple's managed PCC entitlement or a production PCC adapter yet.
            privateCloudCompute: false,
            // This checkout has no ChatGPT client or credential store yet.
            chatGPT: false,
            network: AINetworkMonitor.shared.isConnected,
            onDeviceAppleExplanation: appleStatus.explanation,
            // Apple's PCC model remains a managed-entitlement beta beginning with iOS 27.
            privateCloudComputeExplanation: "Apple Private Cloud Compute is not configured. It requires iOS 27 or later and an Apple-approved managed entitlement."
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

enum AIRequestComplexity: Equatable {
    case focused
    case multiStep
}

/// Intentionally contains no request text, dates, values, or generated output.
struct AIRoutingDiagnosticRecord: Equatable {
    let tier: AITier
    let purpose: AIRequestPurpose
}

enum AIRoutingDiagnostics {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PersonalHealthJournal",
        category: "AIRouting"
    )

    static func record(decision: AIRoutingDecision, purpose: AIRequestPurpose) -> AIRoutingDiagnosticRecord {
        let record = AIRoutingDiagnosticRecord(tier: decision.tier, purpose: purpose)
        logger.info(
            "Selected AI tier: \(record.tier.rawValue, privacy: .public); operation: \(record.purpose.rawValue, privacy: .public)"
        )
        return record
    }
}

enum AIModelRouter {
    // These rows are concise aggregates, not raw journal or HealthKit records.
    // Sixty accommodates a normal 30-day Overall analysis without forcing it
    // away from the on-device model.
    static let practicalOnDeviceAggregateLimit = 60
    // The on-device model has a 4K-token context. Keep room for generated output
    // and framework overhead instead of filling the entire context with input.
    static let practicalOnDeviceInputTokenLimit = 3_000

    static func selectTier(
        for request: ApprovedAIRequest,
        availability: AIProviderAvailability,
        analysisLevel: AIAnalysisLevel = .automatic
    ) throws -> AIRoutingDecision {
        let decision = try selectUnpinnedTier(
            for: request,
            availability: availability,
            analysisLevel: analysisLevel
        )
        guard request.approvedTier == nil || request.approvedTier == decision.tier else {
            throw AIServiceError.routingChangedSinceApproval
        }
        return decision
    }

    private static func selectUnpinnedTier(
        for request: ApprovedAIRequest,
        availability: AIProviderAvailability,
        analysisLevel: AIAnalysisLevel
    ) throws -> AIRoutingDecision {
        if analysisLevel == .localOnly {
            return AIRoutingDecision(
                tier: .journalOnly,
                reason: "You selected Local Only, so this request will be processed inside the app."
            )
        }

        if analysisLevel == .deeperChatGPT {
            guard availability.chatGPT, availability.network else {
                throw AIServiceError.requestedProviderUnavailable
            }
            guard request.authorizesThirdPartyTransfer(to: .chatGPT) else {
                throw AIServiceError.thirdPartyConsentRequired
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
        let estimatedInputTokens = estimateInputTokens(in: request.draft.privacyPreview)
        let exceedsOnDevicePolicy = aggregateCount > practicalOnDeviceAggregateLimit
            || estimatedInputTokens > practicalOnDeviceInputTokenLimit
        let complexity = requestComplexity(for: request.draft)

        if complexity == .multiStep,
           availability.privateCloudCompute,
           availability.network {
            return AIRoutingDecision(
                tier: .privateCloudCompute,
                reason: "This multi-step analysis can use Apple Private Cloud Compute without crossing into a third-party provider."
            )
        }
        if !exceedsOnDevicePolicy, availability.onDeviceApple {
            let reason = complexity == .multiStep
                ? "Apple Private Cloud Compute is unavailable, but this request fits the practical on-device context limit."
                : "The request fits the practical on-device context limit."
            return AIRoutingDecision(tier: .onDeviceApple, reason: reason)
        }
        if availability.privateCloudCompute, availability.network {
            return AIRoutingDecision(tier: .privateCloudCompute, reason: "The request is too large for the on-device policy.")
        }

        // Automatic routing deliberately stays local rather than crossing into ChatGPT.
        let appleExplanation: String
        if exceedsOnDevicePolicy {
            if !availability.network {
                appleExplanation = "No network connection is available for Apple Private Cloud Compute."
            } else {
                appleExplanation = availability.privateCloudComputeExplanation
                    ?? "Apple Private Cloud Compute is currently unavailable."
            }
        } else {
            appleExplanation = availability.onDeviceAppleExplanation
                ?? "No eligible on-device Apple model is available."
        }
        return AIRoutingDecision(tier: .journalOnly, reason: "\(appleExplanation) Local journal analysis was used instead.")
    }

    static func isExactDateQuestion(_ question: String) -> Bool {
        let normalized = question.lowercased()
        return normalized.contains("when did")
            || normalized.contains("which day")
            || normalized.contains("what day")
            || normalized.contains("what date")
    }

    static func requestComplexity(for draft: AIRequestDraft) -> AIRequestComplexity {
        if draft.purpose == .reportNarrative {
            return .multiStep
        }

        guard draft.purpose == .askAboutData,
              let question = draft.analysis?.question?.lowercased() else {
            return .focused
        }
        let relationshipPhrases = [
            " after ", " before ", "affect", "cause", "connection",
            "correlat", "relationship", "related to", "seem to"
        ]
        return relationshipPhrases.contains(where: question.contains)
            ? .multiStep
            : .focused
    }

    /// A deliberately conservative local estimate used only for routing. The
    /// actual model remains responsible for enforcing its precise token limit.
    static func estimateInputTokens(in text: String) -> Int {
        max(1, (text.utf8.count + 3) / 4)
    }
}

enum AIRequestRoutingPreview {
    static func decision(
        for draft: AIRequestDraft,
        availability: AIProviderAvailability = .current,
        analysisLevel: AIAnalysisLevel = .automatic
    ) -> AIRoutingDecision? {
        try? AIModelRouter.selectTier(
            for: AIRequestApproval.approve(draft),
            availability: availability,
            analysisLevel: analysisLevel
        )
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
    let approvedTier: AITier?
    private let authorizedThirdPartyTiers: Set<AITier>

    fileprivate init(
        draft: AIRequestDraft,
        approvedAt: Date,
        approvedTier: AITier? = nil,
        authorizedThirdPartyTiers: Set<AITier> = []
    ) {
        self.draft = draft
        self.approvedAt = approvedAt
        self.approvedTier = approvedTier
        self.authorizedThirdPartyTiers = authorizedThirdPartyTiers
    }

    func authorizesThirdPartyTransfer(to tier: AITier) -> Bool {
        authorizedThirdPartyTiers.contains(tier)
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

    static func approve(
        _ draft: AIRequestDraft,
        for reviewedRoute: AIRoutingDecision,
        at date: Date = .now
    ) -> ApprovedAIRequest {
        ApprovedAIRequest(draft: draft, approvedAt: date, approvedTier: reviewedRoute.tier)
    }

    /// This must only be called after a provider-specific preview and affirmative user action.
    static func approveForChatGPT(_ draft: AIRequestDraft, at date: Date = .now) -> ApprovedAIRequest {
        ApprovedAIRequest(
            draft: draft,
            approvedAt: date,
            approvedTier: .chatGPT,
            authorizedThirdPartyTiers: [.chatGPT]
        )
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

enum AIProviderResponseValidator {
    static func validate(
        _ response: AIServiceResponse,
        for request: ApprovedAIRequest,
        expectedTier: AITier
    ) throws -> AIServiceResponse {
        guard response.requestID == request.draft.id,
              response.tier == expectedTier,
              let text = response.analysisText,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIServiceError.invalidProviderResponse
        }
        return response
    }
}

protocol AIService {
    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse
}

/// A cloud implementation must declare its destination so it cannot be inserted
/// into the wrong routing slot by accident.
protocol AIProviderAdapter: AIService {
    var tier: AITier { get }
}

enum AIServiceError: LocalizedError, Equatable {
    case unsupportedPurpose
    case requestedProviderUnavailable
    case providerUnavailable
    case providerUsageLimitReached
    case thirdPartyConsentRequired
    case providerAdapterMismatch
    case routingChangedSinceApproval
    case invalidProviderResponse

    var errorDescription: String? {
        switch self {
        case .unsupportedPurpose:
            "This AI request type is not supported."
        case .requestedProviderUnavailable:
            "The requested AI provider is not configured or currently available. No information was sent."
        case .providerUnavailable:
            "The selected AI provider is not currently available."
        case .providerUsageLimitReached:
            "The selected AI provider's usage limit was reached. Your journal data was not changed."
        case .thirdPartyConsentRequired:
            "ChatGPT requires a separate review and explicit approval. No information was sent."
        case .providerAdapterMismatch:
            "The configured AI provider does not match the selected destination. No information was sent."
        case .routingChangedSinceApproval:
            "AI availability changed after the preview. Review the request again before continuing. No information was sent."
        case .invalidProviderResponse:
            "The selected AI provider returned an incomplete response. Your journal data was not changed."
        }
    }
}

/// Central entry point for model selection. Views ask for an operation; they do not choose a provider.
struct RoutedAIService: AIService {
    let availability: AIProviderAvailability
    var analysisLevel: AIAnalysisLevel = .automatic
    let privateCloudAdapter: (any AIProviderAdapter)?
    let chatGPTAdapter: (any AIProviderAdapter)?

    init(
        availability: AIProviderAvailability = .current,
        analysisLevel: AIAnalysisLevel = .automatic,
        privateCloudAdapter: (any AIProviderAdapter)? = nil,
        chatGPTAdapter: (any AIProviderAdapter)? = nil
    ) {
        self.availability = availability
        self.analysisLevel = analysisLevel
        self.privateCloudAdapter = privateCloudAdapter
        self.chatGPTAdapter = chatGPTAdapter
    }

    func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
        let decision = try AIModelRouter.selectTier(
            for: request,
            availability: availability,
            analysisLevel: analysisLevel
        )
        _ = AIRoutingDiagnostics.record(decision: decision, purpose: request.draft.purpose)

        switch decision.tier {
        case .journalOnly:
            var response = try await localService(for: request).respond(to: request)
            response.providerNote = decision.reason
            return response
        case .onDeviceApple:
            do {
                let response = try await AppleFoundationModelAIService().respond(to: request)
                return try AIProviderResponseValidator.validate(
                    response,
                    for: request,
                    expectedTier: .onDeviceApple
                )
            } catch {
                // Foundation Models failure must not break the journal or trigger a cloud transfer.
                var response = try await localService(for: request).respond(to: request)
                response.providerNote = "Apple Intelligence could not complete this request. Local journal analysis was used instead; no cloud provider was contacted."
                return response
            }
        case .privateCloudCompute:
            do {
                return try await respond(using: privateCloudAdapter, expectedTier: .privateCloudCompute, to: request)
            } catch {
                // PCC limits and temporary failures stay inside the Apple/local boundary.
                let fallback = AIRoutingDecision(
                    tier: .journalOnly,
                    reason: "Apple Private Cloud Compute could not complete this request. Local journal analysis was used instead; ChatGPT was not contacted."
                )
                _ = AIRoutingDiagnostics.record(decision: fallback, purpose: request.draft.purpose)
                var response = try await localService(for: request).respond(to: request)
                response.providerNote = fallback.reason
                return response
            }
        case .chatGPT:
            guard request.authorizesThirdPartyTransfer(to: .chatGPT) else {
                throw AIServiceError.thirdPartyConsentRequired
            }
            return try await respond(using: chatGPTAdapter, expectedTier: .chatGPT, to: request)
        }
    }

    private func respond(
        using adapter: (any AIProviderAdapter)?,
        expectedTier: AITier,
        to request: ApprovedAIRequest
    ) async throws -> AIServiceResponse {
        guard let adapter else { throw AIServiceError.providerUnavailable }
        guard adapter.tier == expectedTier else { throw AIServiceError.providerAdapterMismatch }
        let response = try await adapter.respond(to: request)
        return try AIProviderResponseValidator.validate(
            response,
            for: request,
            expectedTier: expectedTier
        )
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
