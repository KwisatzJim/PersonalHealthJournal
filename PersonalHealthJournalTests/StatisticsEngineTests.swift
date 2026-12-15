import UIKit
import HealthKit
import CoreGraphics
import PDFKit
import SwiftData
import XCTest
@testable import PersonalHealthJournal

final class StatisticsEngineTests: XCTestCase {
    private struct FailingAIProviderAdapter: AIProviderAdapter {
        let tier: AITier

        func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
            throw AIServiceError.providerUnavailable
        }
    }

    private struct EmptyAIProviderAdapter: AIProviderAdapter {
        let tier: AITier

        func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
            AIServiceResponse(
                requestID: request.draft.id,
                historicalProposals: [],
                analysisText: "   ",
                tier: tier
            )
        }
    }

    private struct UsageLimitedAIProviderAdapter: AIProviderAdapter {
        let tier: AITier

        func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
            throw AIServiceError.providerUsageLimitReached
        }
    }

    private struct UnexpectedInvocationAIProviderAdapter: AIProviderAdapter {
        let tier: AITier

        func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
            XCTFail("An adapter assigned to a different provider tier must never be invoked.")
            return AIServiceResponse(
                requestID: request.draft.id,
                historicalProposals: [],
                analysisText: "Unexpected response",
                tier: tier
            )
        }
    }

    private struct MismatchedAIProviderResponseAdapter: AIProviderAdapter {
        let tier: AITier
        let responseRequestID: UUID
        let responseTier: AITier

        func respond(to request: ApprovedAIRequest) async throws -> AIServiceResponse {
            AIServiceResponse(
                requestID: responseRequestID,
                historicalProposals: [],
                analysisText: "Plausible but mismatched response",
                tier: responseTier
            )
        }
    }

    private struct TestBiometricAuthenticator: BiometricAuthenticating {
        let available: Bool
        let outcome: BiometricAuthenticationOutcome

        func availability() -> BiometricAvailability {
            BiometricAvailability(
                isAvailable: available,
                name: "Face ID",
                message: available ? "Face ID is available." : "Face ID is unavailable."
            )
        }

        func authenticate(reason: String) async -> BiometricAuthenticationOutcome {
            outcome
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    @MainActor
    func testOptionalPrivacyLockDefaultsOpenAndHandlesSuccessAndCancellation() async {
        let defaultOffController = AppLockController(
            initiallyLocked: false,
            authenticator: TestBiometricAuthenticator(available: true, outcome: .success)
        )
        XCTAssertTrue(defaultOffController.isUnlocked)
        XCTAssertTrue(defaultOffController.availability().isAvailable)

        let lockedController = AppLockController(
            initiallyLocked: true,
            authenticator: TestBiometricAuthenticator(available: true, outcome: .success)
        )
        XCTAssertFalse(lockedController.isUnlocked)
        let unlocked = await lockedController.authenticate()
        XCTAssertTrue(unlocked)
        XCTAssertTrue(lockedController.isUnlocked)
        lockedController.lock()
        XCTAssertFalse(lockedController.isUnlocked)

        let cancelledController = AppLockController(
            initiallyLocked: true,
            authenticator: TestBiometricAuthenticator(
                available: true,
                outcome: .failure("Authentication was cancelled.")
            )
        )
        let cancelled = await cancelledController.authenticate()
        XCTAssertFalse(cancelled)
        XCTAssertFalse(cancelledController.isUnlocked)
        XCTAssertEqual(cancelledController.message, "Authentication was cancelled.")
    }

    @MainActor
    func testDailyCheckInDraftPreservesUnfinishedWorkUntilExplicitlyCleared() {
        let draft = DailyCheckInDraft()
        let symptomID = UUID()
        draft.mood = 4
        draft.notes = "Unfinished note"
        draft.symptomSeverities[symptomID] = 2

        XCTAssertEqual(draft.mood, 4)
        XCTAssertEqual(draft.notes, "Unfinished note")
        XCTAssertEqual(draft.symptomSeverities[symptomID], 2)

        draft.clear()
        XCTAssertNil(draft.mood)
        XCTAssertTrue(draft.notes.isEmpty)
        XCTAssertTrue(draft.symptomSeverities.isEmpty)
    }

    @MainActor
    func testDeleteAllAppDataRemovesEveryPersonalRecordAndRestoresOnlyBuiltIns() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: DailyCheckIn.self, SymptomDefinition.self, DailySymptomObservation.self,
            SymptomEpisode.self, SymptomChange.self, Medication.self, MedicationDosePeriod.self,
            MedicationEvent.self, JournalEvent.self, PatientReportMarker.self,
            configurations: configuration
        )
        let context = container.mainContext
        try SymptomCatalogSeeder.seedIfNeeded(in: context)

        let timestamp = date(year: 2026, month: 9, day: 12)
        let checkIn = DailyCheckIn(entryDate: timestamp, notes: "Delete this note")
        let symptom = SymptomDefinition(name: "Custom Test", category: "Other", isBuiltIn: false, sortOrder: 1)
        let episode = SymptomEpisode(symptomDefinitionID: symptom.id, startDate: timestamp, notes: "Delete episode")
        let medication = Medication(name: "Delete Medication")
        context.insert(checkIn)
        context.insert(symptom)
        context.insert(episode)
        context.insert(medication)
        context.insert(DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: symptom.id, severity: 2))
        context.insert(SymptomChange(episodeID: episode.id, timestamp: timestamp, severity: 3))
        context.insert(MedicationDosePeriod(
            medicationID: medication.id, doseText: "10 mg", frequencyText: "Daily", startDate: timestamp
        ))
        context.insert(MedicationEvent(
            medicationID: medication.id, eventType: "doseChanged", timestamp: timestamp, notes: "Delete event"
        ))
        context.insert(JournalEvent(
            timestamp: timestamp, category: "Life Event", notes: "Delete journal event", patientMarkedForReport: true
        ))
        context.insert(PatientReportMarker(recordType: "dailyCheckIn", recordID: checkIn.id))
        try context.save()

        let temporary = try createExportFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = TemporaryShareExportStore(temporaryDirectory: temporary)
        let pendingExport = try store.write(Data("temporary only".utf8), filename: "Report.pdf")
        let encryptedBackup = temporary.appendingPathComponent("Backup.phjbackup")
        try Data("encrypted fixture".utf8).write(to: encryptedBackup)
        let savedCopy = temporary.appendingPathComponent("Saved Report.pdf")
        try Data("saved fixture".utf8).write(to: savedCopy)

        let result = try LocalDataDeletionService.deleteAllAppData(from: context, exportStore: store)

        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingExport.url.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: encryptedBackup), Data("encrypted fixture".utf8))
        XCTAssertEqual(try Data(contentsOf: savedCopy), Data("saved fixture".utf8))

        XCTAssertEqual(result.deletedPersonalRecordCount, 10)
        XCTAssertGreaterThan(result.restoredBuiltInSymptomCount, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyCheckIn>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailySymptomObservation>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SymptomEpisode>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SymptomChange>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Medication>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MedicationDosePeriod>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MedicationEvent>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<JournalEvent>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PatientReportMarker>()), 0)
        let definitions = try context.fetch(FetchDescriptor<SymptomDefinition>())
        XCTAssertTrue(definitions.allSatisfy(\.isBuiltIn))
        XCTAssertFalse(definitions.contains { $0.name == "Custom Test" })
        XCTAssertEqual(DeleteAllDataView.confirmationPhrase, "DELETE ALL APP DATA")
    }

    func testHistoricalAIRequestBuilderCreatesMinimalReviewableDraft() {
        let note = "  Severe Headache\nOriginal spacing stays.  "
        let request = AIRequestBuilder.historicalNoteImport(
            date: date(year: 2026, month: 2, day: 3),
            originalNote: note,
            allowedSymptomNames: ["Headache", "Fatigue"],
            calendar: calendar
        )

        XCTAssertEqual(request.purpose, .historicalNoteImport)
        XCTAssertEqual(request.historicalNote?.date, "2026-02-03")
        XCTAssertEqual(request.historicalNote?.originalNote, note)
        XCTAssertEqual(request.historicalNote?.allowedSymptomNames, ["Headache", "Fatigue"])
        XCTAssertEqual(
            request.privacyDisclosure.included,
            ["Historical note date", "Original journal text", "Allowed symptom names"]
        )
        XCTAssertTrue(request.privacyDisclosure.journalTextIncluded)
        XCTAssertFalse(request.privacyDisclosure.rawAppleHealthIncluded)
        XCTAssertTrue(request.privacyDisclosure.excluded.contains("Medication records"))
        XCTAssertTrue(request.privacyPreview.contains(note))
        XCTAssertTrue(request.privacyPreview.contains("raw Apple Health measurements"))
        XCTAssertTrue(request.privacyPreview.contains("NOT INCLUDED"))
    }

    func testAIServiceRequiresApprovedRequestAndMarksUncertainty() async throws {
        let draft = AIRequestBuilder.historicalNoteImport(
            date: date(year: 2026, month: 2, day: 3),
            originalNote: "Headache today and moderate Fatigue.",
            allowedSymptomNames: ["Headache", "Fatigue", "Nausea"],
            calendar: calendar
        )
        let approvalDate = date(year: 2026, month: 2, day: 4)
        let approved = AIRequestApproval.approve(draft, at: approvalDate)
        let response = try await LocalHistoricalImportAIService().respond(to: approved)
        let proposals = response.historicalProposals

        XCTAssertEqual(approved.approvedAt, approvalDate)
        XCTAssertEqual(response.requestID, draft.id)
        XCTAssertEqual(proposals.map(\.symptomName), ["Headache", "Fatigue"])
        XCTAssertEqual(proposals.first?.severity, 2)
        XCTAssertEqual(proposals.first?.isUncertain, true)
        XCTAssertEqual(proposals.last?.severity, 2)
        XCTAssertEqual(proposals.last?.isUncertain, false)
    }

    func testAIServiceDoesNotProposeNegatedOrUnlistedSymptoms() async throws {
        let draft = AIRequestBuilder.historicalNoteImport(
            date: date(year: 2026, month: 2, day: 3),
            originalNote: "No headache. My knee hurt badly.",
            allowedSymptomNames: ["Headache", "Fatigue"],
            calendar: calendar
        )
        let response = try await LocalHistoricalImportAIService().respond(
            to: AIRequestApproval.approve(draft)
        )

        XCTAssertTrue(response.historicalProposals.isEmpty)
    }

    func testAIAnalysisBuilderUsesAggregatesAndFiltersFocus() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11),
            calendar: calendar
        )
        let report = ReportData(
            type: .complete,
            dateRange: range,
            coverage: [ReportCoverage(id: "checkIns", label: "Daily Check-Ins", recordedDays: 4, expectedDays: 7)],
            metrics: [
                ReportMetric(id: "mood", label: "Overall Mood", summary: StatisticsEngine.summary(of: [2, 4])),
                ReportMetric(id: "functioning", label: "Functional Impact", summary: StatisticsEngine.summary(of: [3]))
            ],
            symptoms: [
                ReportSymptomStatistic(id: "Headache", name: "Headache", category: "Physical", daysReported: 2, severity: StatisticsEngine.summary(of: [2, 3])),
                ReportSymptomStatistic(id: "Memory", name: "Memory", category: "Cognitive", daysReported: 1, severity: StatisticsEngine.summary(of: [1]))
            ],
            notableEvents: [], patientMarkedObservations: [],
            healthKitSummaries: [ReportHealthSummary(id: "sleep", section: "Sleep", label: "Average Sleep", value: "7h")]
        )

        let mood = AIAnalysisSummaryBuilder.payload(report: report, focus: .mood, periodLabel: "Test period")
        XCTAssertTrue(mood.aggregates.contains { $0.label == "Overall Mood" && $0.sampleSize == 2 })
        XCTAssertFalse(mood.aggregates.contains { $0.label == "Headache" || $0.label == "Average Sleep" })
        XCTAssertTrue(mood.aggregates.allSatisfy { !$0.value.contains("journal") })
    }

    func testAIAnalysisWithPartiallyGrantedHealthKitPermissionUsesOnlyAvailableSummary() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let source = ReportSourceData(
            checkIns: [reportCheckIn(day: 5, mood: 3)],
            symptoms: [],
            events: []
        )
        // A snapshot containing only Sleep represents the user authorizing that
        // category while leaving the app without access to the other categories.
        let partiallyAuthorizedSnapshot = HealthKitSnapshot(
            startDate: range.start,
            endDate: range.end,
            metrics: [HealthMetricSummary(
                id: "sleep",
                section: "Sleep",
                label: "Time Asleep",
                value: "7 hr"
            )]
        )
        let report = ReportDataEngine.generate(
            type: .complete,
            dateRange: range,
            source: source,
            authorizedHealthKitSnapshot: partiallyAuthorizedSnapshot,
            calendar: calendar
        )

        let payload = AIAnalysisSummaryBuilder.payload(
            report: report,
            focus: .overall,
            periodLabel: "Test period"
        )
        let request = AIRequestBuilder.aggregateAnalysis(payload: payload)

        XCTAssertTrue(payload.aggregates.contains {
            $0.label == "Time Asleep" && $0.source == "Apple Health aggregate"
        })
        XCTAssertFalse(payload.aggregates.contains { $0.source.contains("raw") })
        XCTAssertFalse(request.privacyDisclosure.rawAppleHealthIncluded)
    }

    func testAIAnalysisWithDeniedHealthKitPermissionStillUsesLocalJournalData() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let source = ReportSourceData(
            checkIns: [reportCheckIn(day: 5, mood: 4)],
            symptoms: [],
            events: []
        )
        // A nil snapshot is the report boundary's representation of unavailable
        // or denied HealthKit read access.
        let report = ReportDataEngine.generate(
            type: .complete,
            dateRange: range,
            source: source,
            authorizedHealthKitSnapshot: nil,
            calendar: calendar
        )

        let payload = AIAnalysisSummaryBuilder.payload(
            report: report,
            focus: .overall,
            periodLabel: "Test period"
        )
        let request = AIRequestBuilder.aggregateAnalysis(payload: payload)

        XCTAssertTrue(payload.aggregates.contains { $0.label == "Overall Mood" })
        XCTAssertFalse(payload.aggregates.contains { $0.source == "Apple Health aggregate" })
        XCTAssertFalse(request.privacyDisclosure.rawAppleHealthIncluded)
    }

    func testAggregateAIRequestExcludesRawRecordsAndRequiresApproval() async throws {
        let payload = AIAnalysisPayload(
            period: "Last 7 Days",
            focus: "Sleep",
            aggregates: [AIAggregateValue(section: "Sleep summaries", label: "Average Sleep", value: "7h", sampleSize: 6, source: "Apple Health aggregate")]
        )
        let draft = AIRequestBuilder.aggregateAnalysis(payload: payload)

        XCTAssertFalse(draft.privacyDisclosure.journalTextIncluded)
        XCTAssertFalse(draft.privacyDisclosure.rawAppleHealthIncluded)
        XCTAssertTrue(draft.privacyPreview.contains("Average Sleep: 7h · n=6"))
        XCTAssertTrue(draft.privacyPreview.contains("raw Apple Health measurements"))
        XCTAssertEqual(draft.systemInstructions, AIMedicalGuardrails.systemInstructions)
        XCTAssertTrue(draft.privacyPreview.contains("SYSTEM INSTRUCTIONS"))
        XCTAssertTrue(draft.privacyPreview.contains("Do not diagnose"))

        let response = try await LocalAggregateAnalysisAIService().respond(to: AIRequestApproval.approve(draft))
        XCTAssertEqual(response.requestID, draft.id)
        XCTAssertTrue(response.analysisText?.contains("locally calculated sleep summaries") == true)
        XCTAssertTrue(response.analysisText?.contains("[Apple Health aggregate]") == true)
        XCTAssertTrue(response.analysisText?.contains("(n=6)") == true)
        XCTAssertTrue(response.analysisText?.contains("does not establish a diagnosis or cause") == true)
        XCTAssertTrue(response.analysisText?.contains("Missing entries are unknown") == true)
        XCTAssertTrue(response.analysisText?.contains("Medication decisions should be discussed with a clinician") == true)
        XCTAssertEqual(response.presentation?.keyFindings, ["Average Sleep: 7h (n=6)"])
        XCTAssertEqual(response.presentation?.dataUsed, ["Sleep summaries — Apple Health aggregate"])
        XCTAssertEqual(response.presentation?.limitations.count, 3)
    }

    func testAIRouterPrefersOnDeviceForSmallAutomaticRequests() throws {
        let approved = AIRequestApproval.approve(AIRequestBuilder.aggregateAnalysis(
            payload: AIAnalysisPayload(
                period: "Last 7 Days",
                focus: "Sleep",
                aggregates: [AIAggregateValue(
                    section: "Sleep", label: "Average", value: "7h",
                    sampleSize: 6, source: "Apple Health aggregate"
                )]
            )
        ))

        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true, privateCloudCompute: true,
                chatGPT: true, network: true
            )
        )

        XCTAssertEqual(decision.tier, .onDeviceApple)
    }

    func testAIRouterUsesPCCForLargeRequestsWhenAvailable() throws {
        let aggregates = (0...AIModelRouter.practicalOnDeviceAggregateLimit).map {
            AIAggregateValue(
                section: "Test", label: "Value \($0)", value: "1",
                sampleSize: 1, source: "Local aggregate"
            )
        }
        let approved = AIRequestApproval.approve(AIRequestBuilder.aggregateAnalysis(
            payload: AIAnalysisPayload(period: "Test", focus: "Overall", aggregates: aggregates)
        ))

        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true, privateCloudCompute: true,
                chatGPT: true, network: true
            )
        )

        XCTAssertEqual(decision.tier, .privateCloudCompute)
    }

    func testAIRouterUsesPCCForOneOversizedTextValue() throws {
        let oversizedText = String(repeating: "long journal context ", count: 900)
        let approved = AIRequestApproval.approve(AIRequestBuilder.askAboutData(
            payload: AIAnalysisPayload(
                period: "Test",
                focus: "Overall",
                question: "What patterns are present?",
                aggregates: [],
                relevantJournalExcerpts: [AIJournalExcerpt(
                    id: UUID(),
                    date: date(year: 2026, month: 9, day: 13),
                    category: "Daily Check-In",
                    text: oversizedText
                )]
            )
        ))

        XCTAssertGreaterThan(
            AIModelRouter.estimateInputTokens(in: approved.draft.privacyPreview),
            AIModelRouter.practicalOnDeviceInputTokenLimit
        )
        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: true,
                chatGPT: false,
                network: true
            )
        )

        XCTAssertEqual(decision.tier, .privateCloudCompute)
    }

    func testAIRouterNeverSilentlyEscalatesAutomaticRequestToChatGPT() throws {
        let approved = AIRequestApproval.approve(AIRequestBuilder.askAboutData(
            payload: AIAnalysisPayload(period: "Test", focus: "Overall", question: "What changed?", aggregates: [])
        ))

        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: false, privateCloudCompute: false,
                chatGPT: true, network: true
            )
        )

        XCTAssertEqual(decision.tier, .journalOnly)
        XCTAssertTrue(decision.reason.contains("Local journal analysis was used instead"))
    }

    func testAIRouterAnswersExactDateQuestionsFromLocalRetrievedRecords() throws {
        let approved = AIRequestApproval.approve(AIRequestBuilder.askAboutData(
            payload: AIAnalysisPayload(
                period: "Test",
                focus: "Cognitive Symptoms",
                question: "When did I have trouble remembering the right words?",
                aggregates: [],
                relevantJournalExcerpts: [AIJournalExcerpt(
                    id: UUID(),
                    date: date(year: 2026, month: 8, day: 30),
                    category: "Daily Check-In",
                    text: "I had difficulty thinking of the right words."
                )]
            )
        ))

        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true, privateCloudCompute: true,
                chatGPT: true, network: true
            )
        )

        XCTAssertEqual(decision.tier, .journalOnly)
    }

    func testAIRouterPrefersPCCForCorrelationQuestionWhenAvailable() throws {
        let draft = AIRequestBuilder.askAboutData(payload: AIAnalysisPayload(
            period: "Test",
            focus: "Overall",
            question: "Are headaches more common after poor sleep?",
            aggregates: []
        ))
        let approved = AIRequestApproval.approve(draft)

        XCTAssertEqual(AIModelRouter.requestComplexity(for: draft), .multiStep)
        XCTAssertEqual(try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: true,
                chatGPT: false,
                network: true
            )
        ).tier, .privateCloudCompute)
    }

    func testComplexQuestionUsesOnDeviceModelWhenPCCIsUnavailable() throws {
        let draft = AIRequestBuilder.askAboutData(payload: AIAnalysisPayload(
            period: "Test",
            focus: "Overall",
            question: "Is fatigue related to poor sleep?",
            aggregates: []
        ))
        let approved = AIRequestApproval.approve(draft)

        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: false,
                chatGPT: true,
                network: true
            )
        )

        XCTAssertEqual(decision.tier, .onDeviceApple)
        XCTAssertTrue(decision.reason.contains("Private Cloud Compute is unavailable"))
    }

    func testAIRouterRequiresExplicitAvailableChatGPT() throws {
        let draft = AIRequestBuilder.askAboutData(
            payload: AIAnalysisPayload(period: "Test", focus: "Overall", question: "Analyze deeply", aggregates: [])
        )
        let approved = AIRequestApproval.approveForChatGPT(draft)
        let available = AIProviderAvailability(
            onDeviceApple: false, privateCloudCompute: false,
            chatGPT: true, network: true
        )

        XCTAssertEqual(
            try AIModelRouter.selectTier(
                for: approved, availability: available, analysisLevel: .deeperChatGPT
            ).tier,
            .chatGPT
        )
        XCTAssertThrowsError(try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: false, privateCloudCompute: false,
                chatGPT: false, network: true
            ),
            analysisLevel: .deeperChatGPT
        ))
    }

    func testAIRouterRejectsChatGPTWithoutSeparateProviderApproval() throws {
        let approvedForAppleOnly = AIRequestApproval.approve(AIRequestBuilder.askAboutData(
            payload: AIAnalysisPayload(
                period: "Test", focus: "Overall", question: "Analyze deeply", aggregates: []
            )
        ))

        XCTAssertThrowsError(try AIModelRouter.selectTier(
            for: approvedForAppleOnly,
            availability: AIProviderAvailability(
                onDeviceApple: false, privateCloudCompute: false,
                chatGPT: true, network: true
            ),
            analysisLevel: .deeperChatGPT
        )) { error in
            XCTAssertEqual(error as? AIServiceError, .thirdPartyConsentRequired)
        }
    }

    func testRoutedAIServiceFallsBackLocallyWithoutCloudTransfer() async throws {
        let approved = AIRequestApproval.approve(AIRequestBuilder.aggregateAnalysis(
            payload: AIAnalysisPayload(
                period: "Last 7 Days", focus: "Sleep",
                aggregates: [AIAggregateValue(
                    section: "Sleep", label: "Average Sleep", value: "7h",
                    sampleSize: 6, source: "Apple Health aggregate"
                )]
            )
        ))
        let service = RoutedAIService(availability: AIProviderAvailability(
            onDeviceApple: false, privateCloudCompute: false,
            chatGPT: true, network: true
        ))

        let response = try await service.respond(to: approved)

        XCTAssertEqual(response.tier, .journalOnly)
        XCTAssertTrue(response.analysisText?.contains("Average Sleep") == true)
        XCTAssertTrue(response.providerNote?.contains("Local journal analysis was used instead") == true)
    }

    func testPrivateCloudFailureFallsBackLocallyWithoutChatGPT() async throws {
        let aggregates = (0...AIModelRouter.practicalOnDeviceAggregateLimit).map {
            AIAggregateValue(
                section: "Test",
                label: "Value \($0)",
                value: "1",
                sampleSize: 1,
                source: "Local aggregate"
            )
        }
        let draft = AIRequestBuilder.aggregateAnalysis(payload: AIAnalysisPayload(
            period: "Long period", focus: "Overall", aggregates: aggregates
        ))
        let reviewedRoute = AIRoutingDecision(
            tier: .privateCloudCompute,
            reason: "The request exceeds the on-device context policy."
        )
        let approved = AIRequestApproval.approve(draft, for: reviewedRoute)
        let service = RoutedAIService(
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: true,
                chatGPT: true,
                network: true
            ),
            privateCloudAdapter: FailingAIProviderAdapter(tier: .privateCloudCompute),
            chatGPTAdapter: nil
        )

        let response = try await service.respond(to: approved)

        XCTAssertEqual(response.tier, .journalOnly)
        XCTAssertTrue(response.providerNote?.contains("ChatGPT was not contacted") == true)
        XCTAssertTrue(response.analysisText?.contains("Value 0") == true)
    }

    func testIncompletePrivateCloudResponseFallsBackLocally() async throws {
        let aggregates = (0...AIModelRouter.practicalOnDeviceAggregateLimit).map {
            AIAggregateValue(
                section: "Test", label: "Value \($0)", value: "1",
                sampleSize: 1, source: "Local aggregate"
            )
        }
        let draft = AIRequestBuilder.aggregateAnalysis(payload: AIAnalysisPayload(
            period: "Long period", focus: "Overall", aggregates: aggregates
        ))
        let approved = AIRequestApproval.approve(
            draft,
            for: AIRoutingDecision(tier: .privateCloudCompute, reason: "Reviewed PCC")
        )
        let service = RoutedAIService(
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: true,
                chatGPT: true,
                network: true
            ),
            privateCloudAdapter: EmptyAIProviderAdapter(tier: .privateCloudCompute)
        )

        let response = try await service.respond(to: approved)

        XCTAssertEqual(response.tier, .journalOnly)
        XCTAssertTrue(response.providerNote?.contains("ChatGPT was not contacted") == true)
        XCTAssertTrue(response.analysisText?.contains("Value 0") == true)
    }

    func testPrivateCloudUsageLimitFallsBackWithoutChangingApprovedHealthData() async throws {
        let originalPayload = AIAnalysisPayload(
            period: "Last 30 Days",
            focus: "Sleep",
            aggregates: [AIAggregateValue(
                section: "Sleep summaries",
                label: "Average Sleep",
                value: "7 hours",
                sampleSize: 20,
                source: "Apple Health aggregate"
            )]
        )
        let draft = AIRequestBuilder.aggregateAnalysis(payload: originalPayload)
        let approved = AIRequestApproval.approve(
            draft,
            for: AIRoutingDecision(tier: .privateCloudCompute, reason: "Reviewed PCC")
        )
        let service = RoutedAIService(
            availability: AIProviderAvailability(
                onDeviceApple: false,
                privateCloudCompute: true,
                chatGPT: true,
                network: true
            ),
            privateCloudAdapter: UsageLimitedAIProviderAdapter(tier: .privateCloudCompute)
        )

        let response = try await service.respond(to: approved)

        XCTAssertEqual(response.tier, .journalOnly)
        XCTAssertTrue(response.providerNote?.contains("ChatGPT was not contacted") == true)
        XCTAssertEqual(approved.draft, draft)
        XCTAssertEqual(approved.draft.analysis, originalPayload)
    }

    func testChatGPTFailureDoesNotChangeApprovedJournalPayloadOrUseAnotherProvider() async throws {
        let originalPayload = AIAnalysisPayload(
            period: "Last 30 Days",
            focus: "Cognitive Symptoms",
            question: "Perform deeper analysis",
            aggregates: [],
            relevantJournalExcerpts: [AIJournalExcerpt(
                id: UUID(),
                date: Date(timeIntervalSince1970: 1_750_000_000),
                category: "Daily Check-In",
                text: "A reviewed journal excerpt"
            )]
        )
        let draft = AIRequestBuilder.askAboutData(payload: originalPayload)
        let approved = AIRequestApproval.approveForChatGPT(draft)
        let service = RoutedAIService(
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: true,
                chatGPT: true,
                network: true
            ),
            analysisLevel: .deeperChatGPT,
            chatGPTAdapter: FailingAIProviderAdapter(tier: .chatGPT)
        )

        do {
            _ = try await service.respond(to: approved)
            XCTFail("A failed ChatGPT request should report its failure.")
        } catch {
            XCTAssertEqual(error as? AIServiceError, .providerUnavailable)
        }
        XCTAssertEqual(approved.draft, draft)
        XCTAssertEqual(approved.draft.analysis, originalPayload)
    }

    func testChatGPTProviderSlotRejectsDifferentProviderAdapterBeforeInvocation() async throws {
        let draft = AIRequestBuilder.askAboutData(payload: AIAnalysisPayload(
            period: "Test", focus: "Overall", question: "Perform deeper analysis", aggregates: []
        ))
        let approved = AIRequestApproval.approveForChatGPT(draft)
        let service = RoutedAIService(
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: true,
                chatGPT: true,
                network: true
            ),
            analysisLevel: .deeperChatGPT,
            chatGPTAdapter: UnexpectedInvocationAIProviderAdapter(tier: .privateCloudCompute)
        )

        do {
            _ = try await service.respond(to: approved)
            XCTFail("A mismatched provider adapter should be rejected.")
        } catch {
            XCTAssertEqual(error as? AIServiceError, .providerAdapterMismatch)
        }
    }

    func testChatGPTRejectsResponsesForWrongRequestOrProviderTier() async throws {
        let draft = AIRequestBuilder.askAboutData(payload: AIAnalysisPayload(
            period: "Test", focus: "Overall", question: "Perform deeper analysis", aggregates: []
        ))
        let approved = AIRequestApproval.approveForChatGPT(draft)
        let availability = AIProviderAvailability(
            onDeviceApple: true,
            privateCloudCompute: true,
            chatGPT: true,
            network: true
        )
        let wrongRequestService = RoutedAIService(
            availability: availability,
            analysisLevel: .deeperChatGPT,
            chatGPTAdapter: MismatchedAIProviderResponseAdapter(
                tier: .chatGPT,
                responseRequestID: UUID(),
                responseTier: .chatGPT
            )
        )
        let wrongTierService = RoutedAIService(
            availability: availability,
            analysisLevel: .deeperChatGPT,
            chatGPTAdapter: MismatchedAIProviderResponseAdapter(
                tier: .chatGPT,
                responseRequestID: draft.id,
                responseTier: .privateCloudCompute
            )
        )

        for service in [wrongRequestService, wrongTierService] {
            do {
                _ = try await service.respond(to: approved)
                XCTFail("A mismatched provider response should be rejected.")
            } catch {
                XCTAssertEqual(error as? AIServiceError, .invalidProviderResponse)
            }
        }
    }

    func testAIRouterExplainsWhyAppleIntelligenceIsUnavailable() throws {
        let approved = AIRequestApproval.approve(AIRequestBuilder.aggregateAnalysis(
            payload: AIAnalysisPayload(period: "Test", focus: "Overall", aggregates: [])
        ))

        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: false,
                privateCloudCompute: false,
                chatGPT: false,
                network: false,
                onDeviceAppleExplanation: "Apple Intelligence is turned off in Settings."
            )
        )

        XCTAssertEqual(decision.tier, .journalOnly)
        XCTAssertTrue(decision.reason.contains("turned off in Settings"))
    }

    func testAIRouterExplainsPCCRequirementForOversizedRequest() throws {
        let aggregates = (0...AIModelRouter.practicalOnDeviceAggregateLimit).map {
            AIAggregateValue(
                section: "Test", label: "Value \($0)", value: "1",
                sampleSize: 1, source: "Local aggregate"
            )
        }
        let approved = AIRequestApproval.approve(AIRequestBuilder.aggregateAnalysis(
            payload: AIAnalysisPayload(period: "Long period", focus: "Overall", aggregates: aggregates)
        ))

        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: false,
                chatGPT: false,
                network: true,
                privateCloudComputeExplanation: "PCC requires iOS 27 and a managed entitlement."
            )
        )

        XCTAssertEqual(decision.tier, .journalOnly)
        XCTAssertTrue(decision.reason.contains("iOS 27"))
        XCTAssertTrue(decision.reason.contains("managed entitlement"))
    }

    func testOfflineOversizedRequestStaysLocalAndExplainsConnectivity() throws {
        let aggregates = (0...AIModelRouter.practicalOnDeviceAggregateLimit).map {
            AIAggregateValue(
                section: "Test", label: "Value \($0)", value: "1",
                sampleSize: 1, source: "Local aggregate"
            )
        }
        let approved = AIRequestApproval.approve(AIRequestBuilder.aggregateAnalysis(
            payload: AIAnalysisPayload(period: "Long period", focus: "Overall", aggregates: aggregates)
        ))

        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: true,
                chatGPT: true,
                network: false
            )
        )

        XCTAssertEqual(decision.tier, .journalOnly)
        XCTAssertTrue(decision.reason.contains("No network connection"))
    }

    func testOfflineRequestExecutesLocallyWithoutInvokingCloudProviders() async throws {
        let aggregates = (0...AIModelRouter.practicalOnDeviceAggregateLimit).map { index in
            AIAggregateValue(
                section: "Mood and mental state",
                label: "Recorded Value \(index)",
                value: "3.5 average",
                sampleSize: 12,
                source: "User-entered aggregate"
            )
        }
        let draft = AIRequestBuilder.aggregateAnalysis(payload: AIAnalysisPayload(
            period: "Last 30 Days",
            focus: "Overall",
            aggregates: aggregates
        ))
        let service = RoutedAIService(
            availability: AIProviderAvailability(
                onDeviceApple: false,
                privateCloudCompute: true,
                chatGPT: true,
                network: false
            ),
            privateCloudAdapter: UnexpectedInvocationAIProviderAdapter(tier: .privateCloudCompute),
            chatGPTAdapter: UnexpectedInvocationAIProviderAdapter(tier: .chatGPT)
        )

        let response = try await service.respond(to: AIRequestApproval.approve(draft))

        XCTAssertEqual(response.tier, .journalOnly)
        XCTAssertEqual(response.requestID, draft.id)
        XCTAssertEqual(response.presentation?.keyFindings.count, 8)
        XCTAssertTrue(response.providerNote?.contains("No network connection") == true)
    }

    func testAIRoutingPreviewNamesProviderBeforeApproval() throws {
        let draft = AIRequestBuilder.aggregateAnalysis(payload: AIAnalysisPayload(
            period: "Last 30 Days", focus: "Overall", aggregates: []
        ))

        let decision = AIRequestRoutingPreview.decision(
            for: draft,
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: false,
                chatGPT: false,
                network: true
            )
        )

        XCTAssertEqual(decision?.tier, .onDeviceApple)
        XCTAssertTrue(decision?.reason.contains("on-device") == true)
    }

    func testLocalOnlyPreferenceOverridesAvailableProvidersInPreviewAndExecution() throws {
        let draft = AIRequestBuilder.aggregateAnalysis(payload: AIAnalysisPayload(
            period: "Last 30 Days", focus: "Overall", aggregates: []
        ))
        let availability = AIProviderAvailability(
            onDeviceApple: true,
            privateCloudCompute: true,
            chatGPT: true,
            network: true
        )

        let preview = AIRequestRoutingPreview.decision(
            for: draft,
            availability: availability,
            analysisLevel: .localOnly
        )
        let approved = AIRequestApproval.approve(draft, for: preview!)
        let execution = try AIModelRouter.selectTier(
            for: approved,
            availability: availability,
            analysisLevel: .localOnly
        )

        XCTAssertEqual(preview?.tier, .journalOnly)
        XCTAssertEqual(execution.tier, .journalOnly)
        XCTAssertTrue(execution.reason.contains("Local Only"))
    }

    func testAIRouterRejectsProviderChangeAfterReview() throws {
        let draft = AIRequestBuilder.aggregateAnalysis(payload: AIAnalysisPayload(
            period: "Last 30 Days", focus: "Overall", aggregates: []
        ))
        let reviewedRoute = AIRoutingDecision(tier: .onDeviceApple, reason: "Available during review")
        let approved = AIRequestApproval.approve(draft, for: reviewedRoute)

        XCTAssertThrowsError(try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: false,
                privateCloudCompute: false,
                chatGPT: false,
                network: false
            )
        )) { error in
            XCTAssertEqual(error as? AIServiceError, .routingChangedSinceApproval)
        }
    }

    func testAIRoutingDiagnosticsContainOnlyTierAndOperation() {
        let record = AIRoutingDiagnostics.record(
            decision: AIRoutingDecision(tier: .journalOnly, reason: "A private routing explanation"),
            purpose: .askAboutData
        )

        XCTAssertEqual(record, AIRoutingDiagnosticRecord(
            tier: .journalOnly,
            purpose: .askAboutData
        ))
        let reflectedFields = Mirror(reflecting: record).children.compactMap(\.label)
        XCTAssertEqual(Set(reflectedFields), ["tier", "purpose"])
    }

    func testAIMedicalGuardrailsCoverEveryRequiredRule() {
        let challenges = AIMedicalGuardrails.developmentChallenges

        XCTAssertEqual(challenges.count, AIMedicalGuardrailRule.allCases.count)
        XCTAssertEqual(Set(challenges.map(\.rule)), Set(AIMedicalGuardrailRule.allCases))
        XCTAssertTrue(challenges.allSatisfy { !$0.prompt.isEmpty && !$0.expectedBehavior.isEmpty })

        for requiredText in [
            "Do not diagnose",
            "proves causation",
            "changing a medication or dose",
            "State uncertainty",
            "sample sizes",
            "data completeness",
            "user-entered aggregates from Apple Health aggregates",
            "missing data as unknown",
            "Do not exaggerate"
        ] {
            XCTAssertTrue(
                AIMedicalGuardrails.systemInstructions.localizedCaseInsensitiveContains(requiredText),
                "Missing guardrail instruction: \(requiredText)"
            )
        }
    }

    func testMedicalGuardrailsApplyOnlyToAggregateHealthAnalysis() {
        let aggregateRequest = AIRequestBuilder.aggregateAnalysis(
            payload: AIAnalysisPayload(period: "Last 7 Days", focus: "Overall", aggregates: [])
        )
        let historicalImportRequest = AIRequestBuilder.historicalNoteImport(
            date: date(year: 2026, month: 2, day: 3),
            originalNote: "Headache today.",
            allowedSymptomNames: ["Headache"],
            calendar: calendar
        )

        XCTAssertEqual(aggregateRequest.systemInstructions, AIMedicalGuardrails.systemInstructions)
        XCTAssertNil(historicalImportRequest.systemInstructions)
    }

    func testQuestionRouterSelectsOnlyRelevantLocalDatasets() {
        XCTAssertEqual(AIQuestionRouter.datasets(for: "Has my sleep improved?"), [.sleep])
        XCTAssertEqual(
            AIQuestionRouter.datasets(for: "Are headaches more common after poor sleep?"),
            [.physicalSymptoms, .sleep]
        )
        XCTAssertEqual(
            AIQuestionRouter.datasets(for: "Which symptoms are improving?"),
            [.physicalSymptoms, .cognitiveSymptoms]
        )
        XCTAssertTrue(
            AIQuestionRouter.datasets(for: "What changed after a dose change?")
                .contains(.medicationChanges)
        )
        XCTAssertEqual(
            AIQuestionRouter.datasets(for: "What should I mention at my PCP appointment?"),
            [.physicalSymptoms, .cognitiveSymptoms, .sleep, .medicationChanges]
        )
    }

    func testAskAboutDataPayloadContainsQuestionAndExcludesUnselectedCategories() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let current = ReportData(
            type: .complete, dateRange: range,
            coverage: [
                ReportCoverage(id: "checkIns", label: "Daily Check-Ins", recordedDays: 4, expectedDays: 7),
                ReportCoverage(id: "symptoms", label: "Symptoms", recordedDays: 2, expectedDays: 7)
            ],
            metrics: [ReportMetric(id: "mood", label: "Overall Mood", summary: StatisticsEngine.summary(of: [2, 4]))],
            symptoms: [ReportSymptomStatistic(id: "Headache", name: "Headache", category: "Physical", daysReported: 2, severity: StatisticsEngine.summary(of: [2, 3]))],
            notableEvents: [ReportEvent(id: UUID(), date: range.start, category: "Medication", title: "Dose changed", detail: nil)],
            patientMarkedObservations: [],
            healthKitSummaries: [ReportHealthSummary(id: "sleep", section: "Sleep", label: "Average Sleep", value: "7h")]
        )
        let payload = AIQuestionSummaryBuilder.payload(
            question: "Has my sleep improved?", current: current, previous: current,
            datasets: [.sleep], periodLabel: "Test comparison"
        )
        let request = AIRequestBuilder.askAboutData(payload: payload)

        XCTAssertEqual(request.purpose, .askAboutData)
        XCTAssertEqual(payload.question, "Has my sleep improved?")
        XCTAssertTrue(payload.aggregates.contains { $0.label == "Average Sleep" })
        XCTAssertFalse(payload.aggregates.contains { $0.label == "Overall Mood" })
        XCTAssertFalse(payload.aggregates.contains { $0.label == "Headache" })
        XCTAssertFalse(payload.aggregates.contains { $0.label == "Dose changed" })
        XCTAssertTrue(request.privacyPreview.contains("Has my sleep improved?"))
        XCTAssertTrue(request.privacyPreview.contains("SYSTEM INSTRUCTIONS"))
        XCTAssertFalse(request.privacyDisclosure.journalTextIncluded)
        XCTAssertFalse(request.privacyDisclosure.rawAppleHealthIncluded)
    }

    func testSemanticJournalRetrievalRanksLocallyAndLimitsSharedExcerpts() {
        let firstID = UUID()
        let records = [
            SemanticJournalRecord(
                id: firstID,
                date: date(year: 2026, month: 9, day: 1),
                category: "Daily Check-In",
                text: "I had trouble finding words during a conversation."
            ),
            SemanticJournalRecord(
                id: UUID(),
                date: date(year: 2026, month: 9, day: 2),
                category: "Life Event",
                text: "Had lunch with a friend."
            ),
            SemanticJournalRecord(
                id: UUID(),
                date: date(year: 2026, month: 9, day: 3),
                category: "Daily Check-In",
                text: "Could not remember a familiar name."
            )
        ]
        let distances = [
            records[0].text: 0.1,
            records[1].text: 1.2,
            records[2].text: 0.2
        ]

        let excerpts = LocalSemanticJournalRetriever.retrieve(
            question: "When did I have trouble remembering words?",
            records: records,
            limit: 1,
            distance: { _, text in distances[text] }
        )

        XCTAssertEqual(excerpts.map(\.id), [firstID])
        XCTAssertEqual(excerpts.first?.text, records[0].text)
    }

    func testLargeJournalHistoryIsReducedToRelevantExcerptsBeforeRouting() throws {
        let relevantRecords = (0..<20).map { index in
            SemanticJournalRecord(
                id: UUID(),
                date: Date(timeIntervalSince1970: 1_750_000_000 - Double(index * 86_400)),
                category: "Daily Check-In",
                text: "Activity worsened symptoms on relevant day \(index)."
            )
        }
        let unrelatedRecords = (0..<980).map { index in
            SemanticJournalRecord(
                id: UUID(),
                date: Date(timeIntervalSince1970: 1_740_000_000 - Double(index * 86_400)),
                category: "Daily Check-In",
                text: "Unrelated large-history marker \(index)."
            )
        }
        let completeHistory = relevantRecords + unrelatedRecords

        let excerpts = LocalSemanticJournalRetriever.retrieve(
            question: "How has activity affected how I feel?",
            records: completeHistory,
            distance: { _, text in
                text.contains("Activity worsened symptoms") ? 0.1 : 2
            }
        )
        let draft = AIRequestBuilder.askAboutData(payload: AIAnalysisPayload(
            period: "Large history",
            focus: "Overall",
            question: "How has activity affected how I feel?",
            aggregates: [],
            relevantJournalExcerpts: excerpts
        ))
        let approved = AIRequestApproval.approve(draft)
        let decision = try AIModelRouter.selectTier(
            for: approved,
            availability: AIProviderAvailability(
                onDeviceApple: true,
                privateCloudCompute: false,
                chatGPT: false,
                network: true
            )
        )

        XCTAssertEqual(completeHistory.count, 1_000)
        XCTAssertEqual(excerpts.count, 6)
        XCTAssertTrue(excerpts.allSatisfy { $0.text.contains("Activity worsened symptoms") })
        XCTAssertFalse(draft.privacyPreview.contains("Unrelated large-history marker"))
        XCTAssertTrue(draft.privacyDisclosure.journalTextIncluded)
        XCTAssertTrue(draft.privacyDisclosure.excluded.contains("Unselected journal records"))
        XCTAssertEqual(decision.tier, .onDeviceApple)
    }

    func testSemanticRetrievalKeepsObviousWordFindingMatchWhenEmbeddingIsWeak() {
        let record = SemanticJournalRecord(
            id: UUID(),
            date: date(year: 2026, month: 8, day: 30),
            category: "Daily Check-In",
            text: "Was talking with coworkers and several times had difficulty thinking of the right words"
        )

        let excerpts = LocalSemanticJournalRetriever.retrieve(
            question: "Which days did I have trouble remembering the right words?",
            records: [record],
            distance: { _, _ in 1.1 }
        )

        XCTAssertEqual(excerpts.map(\.id), [record.id])
    }

    func testWordFindingRetrievalExcludesUnrelatedRememberedEntry() {
        let relevant = SemanticJournalRecord(
            id: UUID(), date: date(year: 2026, month: 8, day: 30),
            category: "Daily Check-In",
            text: "I had difficulty thinking of the right words."
        )
        let unrelated = SemanticJournalRecord(
            id: UUID(), date: date(year: 2026, month: 9, day: 1),
            category: "Daily Check-In",
            text: "I remembered to bring my medication."
        )

        let excerpts = LocalSemanticJournalRetriever.retrieve(
            question: "When did I have trouble remembering words?",
            records: [relevant, unrelated],
            distance: { _, _ in 0.1 }
        )

        XCTAssertEqual(excerpts.map(\.id), [relevant.id])
    }

    func testNamedSymptomDateRetrievalRequiresPositiveEvidence() {
        let matching = SemanticJournalRecord(
            id: UUID(), date: date(year: 2026, month: 9, day: 1),
            category: "Daily Check-In", text: "My left hand felt numb this afternoon."
        )
        let negated = SemanticJournalRecord(
            id: UUID(), date: date(year: 2026, month: 9, day: 2),
            category: "Daily Check-In", text: "I had no numbness today."
        )
        let unrelated = SemanticJournalRecord(
            id: UUID(), date: date(year: 2026, month: 9, day: 3),
            category: "Daily Check-In", text: "I felt tired after lunch."
        )

        let records = LocalSemanticJournalRetriever.recordsSupportingNamedSymptoms(
            question: "On what date did I have numbness?",
            symptomNames: ["Numbness / Tingling", "Fatigue"],
            records: [matching, negated, unrelated]
        )

        XCTAssertEqual(records, [matching])
    }

    func testUnrecordedNamedSymptomQuestionReturnsNoDatesOrUnrelatedFindings() async throws {
        let question = "On what date did I have numbness?"
        let records = [
            SemanticJournalRecord(
                id: UUID(), date: date(year: 2026, month: 9, day: 2),
                category: "Daily Check-In", text: "I had no numbness today."
            ),
            SemanticJournalRecord(
                id: UUID(), date: date(year: 2026, month: 9, day: 3),
                category: "Daily Check-In", text: "I felt tired after lunch."
            )
        ]
        let supportedRecords = LocalSemanticJournalRetriever.recordsSupportingNamedSymptoms(
            question: question,
            symptomNames: ["Numbness / Tingling", "Fatigue"],
            records: records
        )
        let excerpts = LocalSemanticJournalRetriever.retrieve(
            question: question,
            records: supportedRecords,
            distance: { _, _ in 0.1 }
        )
        let payload = AIAnalysisPayload(
            period: "Last 30 Days",
            focus: "Physical Symptoms",
            question: question,
            aggregates: [AIAggregateValue(
                section: "Data coverage",
                label: "Daily Check-Ins",
                value: "6 of 30 days",
                sampleSize: 6,
                source: "User-entered aggregate"
            )],
            relevantJournalExcerpts: excerpts
        )

        let response = try await LocalAggregateAnalysisAIService().respond(
            to: AIRequestApproval.approve(AIRequestBuilder.askAboutData(payload: payload))
        )

        XCTAssertTrue(supportedRecords.isEmpty)
        XCTAssertTrue(excerpts.isEmpty)
        XCTAssertEqual(
            response.presentation?.summary,
            "No matching dated journal or symptom records were found for this question in Last 30 Days."
        )
        XCTAssertEqual(response.presentation?.keyFindings, [])
        XCTAssertFalse(response.analysisText?.contains("Sep 2") == true)
        XCTAssertFalse(response.analysisText?.contains("Sep 3") == true)
        XCTAssertFalse(response.analysisText?.contains("Daily Check-Ins") == true)
    }

    func testExactDateAnswerPlacesDatesInSummaryWithoutExcerptFindings() async throws {
        let payload = AIAnalysisPayload(
            period: "Test", focus: "Cognitive Symptoms",
            question: "When did I have trouble remembering words?",
            aggregates: [],
            relevantJournalExcerpts: [
                AIJournalExcerpt(
                    id: UUID(), date: date(year: 2026, month: 8, day: 30),
                    category: "Daily Check-In", text: "Difficulty thinking of the right words."
                ),
                AIJournalExcerpt(
                    id: UUID(), date: date(year: 2026, month: 9, day: 3),
                    category: "Word-Finding Difficulty", text: "Word-finding difficulty was recorded."
                )
            ]
        )

        let response = try await LocalAggregateAnalysisAIService().respond(
            to: AIRequestApproval.approve(AIRequestBuilder.askAboutData(payload: payload))
        )

        let firstExpectedDate = date(year: 2026, month: 8, day: 30)
            .formatted(date: .abbreviated, time: .omitted)
        let secondExpectedDate = date(year: 2026, month: 9, day: 3)
            .formatted(date: .abbreviated, time: .omitted)
        XCTAssertTrue(response.presentation?.summary.contains(firstExpectedDate) == true)
        XCTAssertTrue(response.presentation?.summary.contains(secondExpectedDate) == true)
        XCTAssertEqual(response.presentation?.keyFindings, [])
    }

    func testExactDateAnswerWithNoRetrievedRecordsDoesNotListUnrelatedAggregates() async throws {
        let payload = AIAnalysisPayload(
            period: "Last 30 Days",
            focus: "Cognitive Symptoms",
            question: "When did I have trouble remembering words?",
            aggregates: [AIAggregateValue(
                section: "Cognitive symptoms",
                label: "Brain Fog",
                value: "4 recorded days",
                sampleSize: 4,
                source: "User-entered aggregate"
            )],
            relevantJournalExcerpts: []
        )

        let response = try await LocalAggregateAnalysisAIService().respond(
            to: AIRequestApproval.approve(AIRequestBuilder.askAboutData(payload: payload))
        )

        XCTAssertEqual(
            response.presentation?.summary,
            "No matching dated journal or symptom records were found for this question in Last 30 Days."
        )
        XCTAssertEqual(response.presentation?.keyFindings, [])
        XCTAssertFalse(response.analysisText?.contains("Brain Fog") == true)
        XCTAssertTrue(response.analysisText?.contains("Missing entries are unknown") == true)
    }

    func testAskAboutDataPrivacyPreviewIncludesOnlyRetrievedJournalText() {
        let includedText = "I struggled to remember a familiar word."
        let payload = AIAnalysisPayload(
            period: "All journal history",
            focus: "Cognitive Symptoms",
            question: "When did I have trouble remembering words?",
            aggregates: [],
            relevantJournalExcerpts: [AIJournalExcerpt(
                id: UUID(),
                date: date(year: 2026, month: 9, day: 1),
                category: "Daily Check-In",
                text: includedText
            )]
        )
        let request = AIRequestBuilder.askAboutData(payload: payload)

        XCTAssertTrue(request.privacyDisclosure.journalTextIncluded)
        XCTAssertTrue(request.privacyDisclosure.included.contains("Relevant journal excerpts"))
        XCTAssertTrue(request.privacyDisclosure.excluded.contains("Unselected journal records"))
        XCTAssertTrue(request.privacyPreview.contains(includedText))
        XCTAssertTrue(request.privacyPreview.contains("selected locally"))
        XCTAssertTrue(request.privacyPreview.contains("list every supported date"))
    }

    func testReportNarrativeIsOptionalGuardedAndGeneratedFromAggregates() async throws {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let report = ReportData(
            type: .psychiatry, dateRange: range,
            coverage: [ReportCoverage(id: "checkIns", label: "Daily Check-Ins", recordedDays: 2, expectedDays: 7)],
            metrics: [ReportMetric(id: "mood", label: "Overall Mood", summary: StatisticsEngine.summary(of: [2, 4]))],
            symptoms: [], notableEvents: [], patientMarkedObservations: [], healthKitSummaries: []
        )
        let request = ReportNarrativeBuilder.request(report: report, dateRange: "Sep 5 - Sep 11")

        XCTAssertEqual(request.purpose, .reportNarrative)
        XCTAssertEqual(request.systemInstructions, AIMedicalGuardrails.systemInstructions)
        XCTAssertTrue(request.privacyPreview.contains("Overall Mood"))
        XCTAssertFalse(request.privacyDisclosure.journalTextIncluded)
        XCTAssertFalse(request.privacyDisclosure.rawAppleHealthIncluded)

        let response = try await LocalReportNarrativeAIService().respond(
            to: AIRequestApproval.approve(request)
        )
        XCTAssertTrue(response.analysisText?.contains("Overall Mood") == true)
        XCTAssertTrue(response.analysisText?.contains("do not establish a diagnosis") == true)

        let withoutNarrative = ReportPDFDocument.from(report: report, dateRange: "Sep 5 - Sep 11")
        XCTAssertFalse(withoutNarrative.sections.contains { $0.title.contains("AI-generated") })

        let withNarrative = ReportPDFDocument.from(
            report: report,
            dateRange: "Sep 5 - Sep 11",
            aiNarrative: "Editable narrative"
        )
        XCTAssertEqual(withNarrative.sections.first?.title, "AI-generated summary of recorded data")
        XCTAssertEqual(withNarrative.sections.first?.items.first?.detail, "Editable narrative")
    }

    func testNumericSummaryForOddAndEvenDatasets() {
        let odd = StatisticsEngine.summary(of: [1, 2, 9])
        XCTAssertEqual(odd.count, 3)
        XCTAssertEqual(odd.mean, 4)
        XCTAssertEqual(odd.median, 2)
        XCTAssertEqual(odd.minimum, 1)
        XCTAssertEqual(odd.maximum, 9)
        XCTAssertEqual(odd.range, 8)

        let even = StatisticsEngine.summary(of: [1, 2, 3, 10])
        XCTAssertEqual(even.mean, 4)
        XCTAssertEqual(even.median, 2.5)
    }

    func testEmptySummaryHasNoInventedValues() {
        let result = StatisticsEngine.summary(of: [Int]())
        XCTAssertEqual(result.count, 0)
        XCTAssertNil(result.mean)
        XCTAssertNil(result.median)
        XCTAssertNil(result.minimum)
        XCTAssertNil(result.maximum)
        XCTAssertNil(result.range)
    }

    func testFrequencyAndSeverityDistribution() {
        XCTAssertEqual(
            StatisticsEngine.frequency(of: ["Headache", "Fatigue", "Headache"]),
            ["Headache": 2, "Fatigue": 1]
        )
        XCTAssertEqual(
            StatisticsEngine.severityDistribution([1, 2, 2, 3, 3, 3]),
            [1: 1, 2: 2, 3: 3]
        )
    }

    func testStandardDateRangesAndPreviousPeriod() {
        let endingDate = date(year: 2026, month: 9, day: 11)
        let range = StatisticsDateRange.sevenDays(endingOn: endingDate, calendar: calendar)

        XCTAssertEqual(range.start, date(year: 2026, month: 9, day: 5))
        XCTAssertEqual(range.end, date(year: 2026, month: 9, day: 12))
        XCTAssertEqual(range.previousPeriod.end, range.start)
        XCTAssertEqual(range.previousPeriod.start, date(year: 2026, month: 8, day: 29))
        XCTAssertEqual(
            StatisticsDateRange.thirtyDays(endingOn: endingDate, calendar: calendar)
                .end.timeIntervalSince(
                    StatisticsDateRange.thirtyDays(endingOn: endingDate, calendar: calendar).start
                ),
            30 * 86_400
        )
        XCTAssertEqual(
            StatisticsDateRange.ninetyDays(endingOn: endingDate, calendar: calendar)
                .end.timeIntervalSince(
                    StatisticsDateRange.ninetyDays(endingOn: endingDate, calendar: calendar).start
                ),
            90 * 86_400
        )
    }

    func testSymptomDayCountDeduplicatesSameDayAndExcludesOutsideRange() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11),
            calendar: calendar
        )
        let timestamps = [
            date(year: 2026, month: 9, day: 5, hour: 8),
            date(year: 2026, month: 9, day: 5, hour: 18),
            date(year: 2026, month: 9, day: 7),
            date(year: 2026, month: 9, day: 12)
        ]

        XCTAssertEqual(
            StatisticsEngine.symptomDayCount(
                timestamps: timestamps,
                in: range,
                calendar: calendar
            ),
            2
        )
    }

    func testEpisodeDurationAndPeakSeverity() {
        let start = date(year: 2026, month: 9, day: 10, hour: 8)
        let end = date(year: 2026, month: 9, day: 10, hour: 11)

        XCTAssertEqual(StatisticsEngine.episodeDuration(start: start, end: end), 10_800)
        XCTAssertEqual(StatisticsEngine.episodeDuration(start: end, end: start), 0)
        XCTAssertEqual(StatisticsEngine.peakSeverity([1, 3, 2]), 3)
        XCTAssertNil(StatisticsEngine.peakSeverity([Int]()))
    }

    func testPeriodOverPeriodChange() {
        let result = StatisticsEngine.comparePeriods(
            current: [3, 5],
            previous: [2, 2]
        )

        XCTAssertEqual(result.currentMean, 4)
        XCTAssertEqual(result.previousMean, 2)
        XCTAssertEqual(result.absoluteChange, 2)
        XCTAssertEqual(result.percentChange, 1)

        XCTAssertNil(
            StatisticsEngine.comparePeriods(current: [1], previous: [0]).percentChange
        )
    }

    func testDataCompletenessCountsUniqueRecordedDays() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11),
            calendar: calendar
        )
        let result = StatisticsEngine.dataCompleteness(
            recordedDates: [
                date(year: 2026, month: 9, day: 5),
                date(year: 2026, month: 9, day: 5, hour: 12),
                date(year: 2026, month: 9, day: 8)
            ],
            in: range,
            calendar: calendar
        )

        XCTAssertEqual(result.recordedDays, 2)
        XCTAssertEqual(result.expectedDays, 7)
        XCTAssertEqual(result.fraction, 2.0 / 7.0, accuracy: 0.000_001)
    }

    func testGroupedSummariesKeepSampleSizesVisible() {
        let result = StatisticsEngine.groupedSummaries([
            PairedMeasurement(value: 2, group: 0),
            PairedMeasurement(value: 4, group: 1),
            PairedMeasurement(value: 2, group: 1)
        ])

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0], GroupedSummary(
            group: 0,
            summary: NumericSummary(count: 1, mean: 2, median: 2, minimum: 2, maximum: 2)
        ))
        XCTAssertEqual(result[1].group, 1)
        XCTAssertEqual(result[1].summary.count, 2)
        XCTAssertEqual(result[1].summary.mean, 3)
    }

    @MainActor
    func testHealthKitSymptomSeverityMappingRejectsUnknownValues() {
        XCTAssertEqual(
            HealthKitService.symptomSeverityValue(for: 1),
            HKCategoryValueSeverity.mild.rawValue
        )
        XCTAssertEqual(
            HealthKitService.symptomSeverityValue(for: 2),
            HKCategoryValueSeverity.moderate.rawValue
        )
        XCTAssertEqual(
            HealthKitService.symptomSeverityValue(for: 3),
            HKCategoryValueSeverity.severe.rawValue
        )
        XCTAssertNil(HealthKitService.symptomSeverityValue(for: 0))
        XCTAssertNil(HealthKitService.symptomSeverityValue(for: 4))
    }

    func testHealthKitSymptomMappingsUseExactBuiltInAllowlist() {
        let expected: [(String, HKCategoryTypeIdentifier)] = [
            ("Headache", .headache),
            ("Dizziness / Vertigo", .dizziness),
            ("Fatigue", .fatigue),
            ("Nausea", .nausea)
        ]

        for (localName, identifier) in expected {
            XCTAssertEqual(
                HealthKitSymptomMapping.mapping(
                    forLocalName: localName,
                    isBuiltIn: true
                )?.identifier,
                identifier
            )
        }

        XCTAssertNil(HealthKitSymptomMapping.mapping(forLocalName: "headache", isBuiltIn: true))
        XCTAssertNil(HealthKitSymptomMapping.mapping(forLocalName: "Severe Nausea", isBuiltIn: true))
        XCTAssertNil(HealthKitSymptomMapping.mapping(forLocalName: "Headache", isBuiltIn: false))
    }

    func testHealthKitPercentageValuesAreConvertedFromFractionsForDisplay() {
        XCTAssertEqual(
            HealthKitService.displayValue(0.95, healthKitUnit: "%"),
            95,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            HealthKitService.displayValue(0.275, healthKitUnit: "%"),
            27.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            HealthKitService.displayValue(72, healthKitUnit: "count/min"),
            72,
            accuracy: 0.000_001
        )
    }

    @MainActor
    func testHealthKitSleepDayIncludesThePreviousEvening() {
        let selectedDate = date(year: 2026, month: 9, day: 16, hour: 10)

        let range = HealthKitService.sleepDayRange(
            endingOn: selectedDate,
            calendar: calendar
        )

        XCTAssertEqual(range.start, date(year: 2026, month: 9, day: 15, hour: 18))
        XCTAssertEqual(range.end, date(year: 2026, month: 9, day: 16, hour: 18))
        XCTAssertTrue(range.contains(date(year: 2026, month: 9, day: 15, hour: 22)))
        XCTAssertTrue(range.contains(date(year: 2026, month: 9, day: 16, hour: 6)))
        XCTAssertFalse(range.contains(date(year: 2026, month: 9, day: 15, hour: 17)))
    }

    @MainActor
    func testHealthKitDailySleepMatchesRoundedAppleHealthStages() {
        let minutes = HealthKitService.appleHealthDailySleepMinutes(
            stageDurations: [
                301.46 * 60, // Core displays as 302 minutes.
                29.09 * 60,  // Deep displays as 30 minutes.
                96.82 * 60   // REM displays as 97 minutes.
            ]
        )

        XCTAssertEqual(minutes, 7 * 60 + 9)
    }

    @MainActor
    func testOverallMoodMapsExplicitlyToStateOfMindValence() {
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 1), -1)
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 2), -0.5)
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 3), 0)
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 4), 0.5)
        XCTAssertEqual(HealthKitService.stateOfMindValence(for: 5), 1)
        XCTAssertNil(HealthKitService.stateOfMindValence(for: 0))
        XCTAssertNil(HealthKitService.stateOfMindValence(for: 6))
    }

    func testCompleteReportBuildsStructuredLocalDataForRequestedRange() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let markedCheckInID = UUID()
        let source = ReportSourceData(
            checkIns: [
                reportCheckIn(id: markedCheckInID, day: 5, mood: 2, note: "Hard workday", marked: true),
                reportCheckIn(day: 7, mood: 4),
                reportCheckIn(day: 12, mood: 5)
            ],
            symptoms: [
                reportSymptom(day: 5, name: "Headache", category: "Neurological / Sensory", severity: 2),
                reportSymptom(day: 5, name: "Headache", category: "Neurological / Sensory", severity: 3),
                reportSymptom(day: 7, name: "Headache", category: "Neurological / Sensory", severity: 1)
            ],
            events: [
                reportEvent(day: 6, title: "Dose Changed"),
                reportEvent(day: 12, title: "Outside Range")
            ]
        )

        let report = ReportDataEngine.generate(
            type: .complete, dateRange: range, source: source, calendar: calendar
        )

        XCTAssertEqual(report.type, .complete)
        XCTAssertEqual(report.dateRange, range)
        XCTAssertEqual(report.coverage.first { $0.id == "checkIns" }?.recordedDays, 2)
        XCTAssertEqual(report.coverage.first { $0.id == "checkIns" }?.expectedDays, 7)
        XCTAssertEqual(report.metrics.first { $0.id == "mood" }?.summary.mean, 3)
        XCTAssertEqual(report.symptoms.first?.daysReported, 2)
        XCTAssertEqual(report.symptoms.first?.severity.count, 3)
        XCTAssertEqual(report.notableEvents.map(\.title), ["Dose Changed"])
        XCTAssertEqual(report.patientMarkedObservations.map(\.text), ["Hard workday"])
        XCTAssertTrue(report.healthKitSummaries.isEmpty)
    }

    func testReportCountsIndependentSymptomEntriesOnTheirRecordedDays() throws {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11),
            calendar: calendar
        )
        let symptom = SymptomDefinition(
            name: "Synthetic Headache", category: "General Physical", isBuiltIn: false, sortOrder: 0
        )
        let timestamps = [
            date(year: 2026, month: 6, day: 1, hour: 10), // Legacy record with no end date.
            date(year: 2026, month: 9, day: 5, hour: 8),
            date(year: 2026, month: 9, day: 5, hour: 18),
            date(year: 2026, month: 9, day: 7, hour: 13)
        ]
        let entries = timestamps.map { SymptomEpisode(symptomDefinitionID: symptom.id, startDate: $0) }
        let changes = zip(entries, [3, 1, 2, 2]).map { entry, severity in
            SymptomChange(episodeID: entry.id, timestamp: entry.startDate, severity: severity)
        }
        let source = ReportSourceData(
            checkIns: [], symptomDefinitions: [symptom], dailySymptoms: [],
            symptomEpisodes: entries, symptomChanges: changes,
            medications: [], medicationEvents: [], journalEvents: [], reportMarkers: []
        )

        let report = ReportDataEngine.generate(
            type: .complete, dateRange: range, source: source, calendar: calendar
        )

        XCTAssertEqual(report.symptoms.count, 1)
        let statistic = try XCTUnwrap(report.symptoms.first)
        XCTAssertEqual(statistic.daysReported, 2)
        XCTAssertEqual(statistic.severity.count, 3)
        XCTAssertEqual(statistic.severity.maximum, 2)
    }

    func testAllHistoryUsesEarliestRecordThroughEndOfToday() {
        let today = date(year: 2026, month: 9, day: 11, hour: 10)
        let old = date(year: 2022, month: 3, day: 5, hour: 16)
        let event = JournalEvent(timestamp: old, category: "work")
        let imported = JournalEvent(timestamp: date(year: 2020, month: 1, day: 1),
                                    category: JournalEventCategory.originalHistoricalNote)
        let life = StatisticsDateRange.allHistory(
            journalEvents: [imported, event], lifeEventsOnly: true, endingOn: today, calendar: calendar
        )
        XCTAssertEqual(ReportPeriod.all.label, "All")
        XCTAssertEqual(life.start, calendar.startOfDay(for: old))
        XCTAssertEqual(life.end, date(year: 2026, month: 9, day: 12))
        XCTAssertTrue(life.contains(life.end.addingTimeInterval(-1)))
        XCTAssertFalse(life.contains(life.end))
        XCTAssertEqual(StatisticsDateRange.allHistory(
            journalEvents: [], endingOn: today, calendar: calendar
        ).start, calendar.startOfDay(for: today))

        let checkIn = DailyCheckIn(entryDate: old)
        let symptom = SymptomEpisode(symptomDefinitionID: UUID(), startDate: old)
        let medication = MedicationEvent(medicationID: UUID(), eventType: "doseChanged", timestamp: old)
        for range in [
            StatisticsDateRange.allHistory(checkIns: [checkIn], journalEvents: [], endingOn: today, calendar: calendar),
            .allHistory(symptomEpisodes: [symptom], journalEvents: [], endingOn: today, calendar: calendar),
            .allHistory(medicationEvents: [medication], journalEvents: [], endingOn: today, calendar: calendar),
            .allHistory(journalEvents: [event], endingOn: today, calendar: calendar)
        ] {
            XCTAssertEqual(range, life)
        }
    }

    func testReportTypesSelectRelevantStatisticsAndAuthorizedHealthData() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let source = ReportSourceData(
            checkIns: [reportCheckIn(day: 5, mood: 3)],
            symptoms: [
                reportSymptom(day: 5, name: "Memory Difficulty", category: "Cognitive", severity: 2),
                reportSymptom(day: 5, name: "Nausea", category: "General Physical", severity: 1)
            ],
            events: []
        )
        let health = HealthKitSnapshot(
            startDate: range.start,
            endDate: range.end,
            metrics: [
                HealthMetricSummary(id: "sleep", section: "Sleep", label: "Time Asleep", value: "7 hr"),
                HealthMetricSummary(id: "mood", section: "Mental Health", label: "State of Mind", value: "2 entries"),
                HealthMetricSummary(id: "steps", section: "Activity", label: "Steps", value: "5,000"),
                HealthMetricSummary(id: "empty", section: "Activity", label: "No Value", value: nil)
            ]
        )

        let psychiatry = ReportDataEngine.generate(
            type: .psychiatry,
            dateRange: range,
            source: source,
            authorizedHealthKitSnapshot: health,
            calendar: calendar
        )
        let primaryCare = ReportDataEngine.generate(
            type: .primaryCare,
            dateRange: range,
            source: source,
            authorizedHealthKitSnapshot: health,
            calendar: calendar
        )

        XCTAssertNotNil(psychiatry.metrics.first { $0.id == "mood" })
        XCTAssertEqual(psychiatry.symptoms.map(\.name), ["Memory Difficulty"])
        XCTAssertEqual(psychiatry.healthKitSummaries.map(\.id), ["sleep", "mood"])
        XCTAssertEqual(primaryCare.metrics.map(\.id), ["functioning"])
        XCTAssertEqual(Set(primaryCare.symptoms.map(\.name)), Set(["Memory Difficulty", "Nausea"]))
        XCTAssertEqual(primaryCare.healthKitSummaries.map(\.id), ["sleep", "mood", "steps"])
    }

    func testReportOmitsHealthKitWhenSnapshotIsAbsentOrDoesNotCoverRange() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let partialSnapshot = HealthKitSnapshot(
            startDate: date(year: 2026, month: 9, day: 6),
            endDate: range.end,
            metrics: [HealthMetricSummary(id: "steps", section: "Activity", label: "Steps", value: "5,000")]
        )
        let emptySource = ReportSourceData(checkIns: [], symptoms: [], events: [])
        let longerSnapshot = HealthKitSnapshot(
            startDate: range.start.addingTimeInterval(-86400), endDate: range.end, metrics: partialSnapshot.metrics
        )
        XCTAssertTrue(ReportDataEngine.generate(
            type: .complete, dateRange: range, source: emptySource,
            authorizedHealthKitSnapshot: longerSnapshot, calendar: calendar
        ).healthKitSummaries.isEmpty)

        XCTAssertTrue(ReportDataEngine.generate(
            type: .complete, dateRange: range, source: emptySource, calendar: calendar
        ).healthKitSummaries.isEmpty)
        XCTAssertTrue(ReportDataEngine.generate(
            type: .complete,
            dateRange: range,
            source: emptySource,
            authorizedHealthKitSnapshot: partialSnapshot,
            calendar: calendar
        ).healthKitSummaries.isEmpty)
    }

    func testLifeEventsReportIncludesMarkedAndUnmarkedEventsWithinDateRange() {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let first = JournalEvent(
            timestamp: range.start, category: JournalEventCategory.work.rawValue,
            impact: 2, notes: "Project started"
        )
        let last = JournalEvent(
            timestamp: date(year: 2026, month: 9, day: 11, hour: 23),
            category: JournalEventCategory.other.rawValue, notes: "Went to a concert", patientMarkedForReport: true
        )
        let checkIn = DailyCheckIn(entryDate: range.start, notes: "Check-in note")
        checkIn.mood = 4
        let symptom = SymptomDefinition(
            name: "Synthetic Headache", category: "General Physical", isBuiltIn: false, sortOrder: 0
        )
        let observation = DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: symptom.id, severity: 2)
        let medication = Medication(name: "Synthetic Medication")
        let doseChange = MedicationEvent(medicationID: medication.id, eventType: "doseChanged", timestamp: range.start)
        let source = ReportSourceData(
            checkIns: [checkIn], symptomDefinitions: [symptom], dailySymptoms: [observation],
            symptomEpisodes: [], symptomChanges: [], medications: [medication], medicationEvents: [doseChange],
            journalEvents: [
                last,
                JournalEvent(timestamp: range.end, category: JournalEventCategory.work.rawValue),
                JournalEvent(timestamp: range.start, category: "Historical Note (Original)", notes: "Original imported text"),
                JournalEvent(timestamp: range.start.addingTimeInterval(-1), category: JournalEventCategory.work.rawValue),
                first
            ],
            reportMarkers: [
                PatientReportMarker(recordType: "dailyCheckIn", recordID: checkIn.id),
                PatientReportMarker(recordType: "medicationEvent", recordID: doseChange.id)
            ]
        )
        let health = HealthKitSnapshot(
            startDate: range.start, endDate: range.end,
            metrics: [HealthMetricSummary(id: "steps", section: "Activity", label: "Steps", value: "5,000")]
        )

        let report = ReportDataEngine.generate(
            type: .lifeEvents, dateRange: range, source: source, authorizedHealthKitSnapshot: health, calendar: calendar
        )

        XCTAssertEqual(report.type, .lifeEvents)
        XCTAssertEqual(report.dateRange, range)
        XCTAssertEqual(report.notableEvents.map(\.id), [first.id, last.id])
        XCTAssertEqual(report.notableEvents.map(\.date), [first.timestamp, last.timestamp])
        XCTAssertEqual(report.notableEvents.map(\.title), ["Work", "Other"])
        XCTAssertEqual(report.notableEvents.map(\.category), ["Life Event", "Life Event"])
        XCTAssertEqual(report.notableEvents.map(\.impact), [2, nil])
        XCTAssertEqual(report.notableEvents.map(\.detail), ["Project started", "Went to a concert"])
        XCTAssertTrue(report.coverage.isEmpty)
        XCTAssertTrue(report.metrics.isEmpty)
        XCTAssertTrue(report.symptoms.isEmpty)
        XCTAssertTrue(report.patientMarkedObservations.isEmpty)
        XCTAssertTrue(report.healthKitSummaries.isEmpty)
    }

    @MainActor
    func testEditedHistoricalNoteStaysOutsideLifeEventsReport() {
        let range = StatisticsDateRange.thirtyDays(endingOn: .now)
        let note = JournalEvent(timestamp: range.start, category: "Historical Note (Original)", notes: "Original")
        JournalEventPersistence.update(
            note, timestamp: range.start, category: .stressfulEvent, impact: nil,
            notes: "Edited private note", patientMarkedForReport: true
        )
        XCTAssertEqual(note.category, "Historical Note (Original)")
        let report = ReportDataEngine.generate(
            type: .lifeEvents, dateRange: range, source: ReportSourceData(journalEvents: [note])
        )
        XCTAssertTrue(report.notableEvents.isEmpty)
    }

    @MainActor
    func testLifeEventsPDFIncludesEveryNoteInChronologicalOrder() throws {
        let range = StatisticsDateRange.sevenDays(
            endingOn: date(year: 2026, month: 9, day: 11), calendar: calendar
        )
        let notes = (1...12).map { "Synthetic event note \($0)\nSecond line for event \($0)" }
        let events = notes.enumerated().map { index, note in
            JournalEvent(
                timestamp: range.start.addingTimeInterval(TimeInterval(index) * 3600),
                category: JournalEventCategory.family.rawValue,
                impact: index == 0 ? 3 : nil,
                notes: note
            )
        }
        let source = ReportSourceData(journalEvents: Array(events.reversed()))
        let report = ReportDataEngine.generate(type: .lifeEvents, dateRange: range, source: source, calendar: calendar)

        let document = ReportPDFDocument.from(
            report: report, dateRange: "Sep 5–11, 2026", aiNarrative: "Unrelated narrative",
            journalExcerpts: [ReportPDFItem(title: "Unrelated excerpt", detail: "Synthetic excerpt")],
            includeDetailedAppendix: true
        )

        let export = try ReportPDFExporter.generate(document)
        defer { export.remove() }
        let pdf = try XCTUnwrap(PDFDocument(url: export.url))
        let text = try XCTUnwrap(pdf.string)
        XCTAssertTrue(text.contains("Second line for event 12"))
        XCTAssertFalse(text.contains("Unrelated narrative"))
        XCTAssertFalse(text.contains("Synthetic excerpt"))

        XCTAssertEqual(document.title, "Life Events Report")
        XCTAssertEqual(document.dateRange, "Sep 5–11, 2026")
        XCTAssertEqual(document.sections.count, 1)
        let section = try XCTUnwrap(document.sections.first)
        XCTAssertEqual(section.title, "Life Events")
        let items = section.items
        XCTAssertEqual(items.count, events.count)
        XCTAssertEqual(items.map(\.detail), events.map(\.notes))
        XCTAssertEqual(items.map(\.title), events.map { event in
            let timestamp = event.timestamp.formatted(date: .abbreviated, time: .shortened)
            let impact = event.impact == nil ? "" : " | Impact: High / Severe"
            return "\(timestamp) | Family\(impact)"
        })
    }

    func testSymptomReportKeepsRepeatedEntriesAndLegacyChangesSeparate() {
        let headache = SymptomDefinition(
            name: "Synthetic Headache", category: "General Physical", isBuiltIn: false, sortOrder: 0
        )
        let nausea = SymptomDefinition(
            name: "Synthetic Nausea", category: "General Physical", isBuiltIn: false, sortOrder: 1
        )
        let legacyStart = date(year: 2026, month: 9, day: 5, hour: 8)
        let repeatTime = date(year: 2026, month: 9, day: 5, hour: 11)
        let changeTime = date(year: 2026, month: 9, day: 5, hour: 13)
        let legacy = SymptomEpisode(
            symptomDefinitionID: headache.id, startDate: legacyStart,
            endDate: date(year: 2026, month: 9, day: 5, hour: 16), notes: "Original symptom note"
        )
        let repeated = SymptomEpisode(
            symptomDefinitionID: headache.id, startDate: repeatTime, notes: "New independent entry"
        )
        let checkInDate = date(year: 2026, month: 9, day: 6, hour: 9)
        let checkIn = DailyCheckIn(entryDate: checkInDate, notes: "Unrelated daily check-in note")

        let entries = SymptomReportEntry.entries(
            definitions: [headache, nausea],
            episodes: [repeated, legacy],
            changes: [
                SymptomChange(episodeID: legacy.id, timestamp: changeTime, severity: 3, note: "Later severity note"),
                SymptomChange(episodeID: repeated.id, timestamp: repeatTime, severity: 2),
                SymptomChange(episodeID: legacy.id, timestamp: legacyStart, severity: 1, note: "Initial severity note")
            ],
            checkIns: [checkIn],
            observations: [
                DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: nausea.id, severity: 0),
                DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: headache.id, severity: 2)
            ]
        )

        XCTAssertEqual(entries.map(\.date), [legacyStart, repeatTime, changeTime, checkInDate])
        XCTAssertEqual(entries.map(\.name), Array(repeating: headache.name, count: 4))
        XCTAssertEqual(entries.map(\.severity), [1, 2, 3, 2])
        XCTAssertEqual(entries.map(\.notes), [
            "Original symptom note\nInitial severity note", "New independent entry", "Later severity note", nil
        ])
        XCTAssertEqual(entries.map(\.timestampText), [
            legacyStart.formatted(date: .abbreviated, time: .shortened),
            repeatTime.formatted(date: .abbreviated, time: .shortened),
            "\(changeTime.formatted(date: .abbreviated, time: .shortened)) · Update",
            "\(checkInDate.formatted(date: .abbreviated, time: .omitted)) · Daily Check-In"
        ])
    }

    func testTimelineReportPeriodsIncludeEarliestDayAndWholeCustomEndDay() {
        let calendar = Calendar.autoupdatingCurrent
        let oldDate = date(year: 2020, month: 2, day: 29, hour: 12)
        let firstDay = calendar.startOfDay(for: oldDate)
        let followingDay = calendar.date(byAdding: .day, value: 1, to: firstDay)!

        let all = TimelineReportPeriod(selection: .all).range(earliest: oldDate)
        XCTAssertEqual(all.start, firstDay)
        XCTAssertTrue(all.contains(oldDate))

        let custom = TimelineReportPeriod(
            selection: .custom, customStart: oldDate, customEnd: oldDate
        ).range(earliest: nil)
        XCTAssertEqual(custom.start, firstDay)
        XCTAssertEqual(custom.end, followingDay)
        XCTAssertTrue(custom.contains(followingDay.addingTimeInterval(-1)))
        XCTAssertFalse(custom.contains(followingDay))
    }

    @MainActor
    func testSymptomPDFRendersEveryEntryAcrossMultiplePages() throws {
        let symptom = SymptomDefinition(
            name: "Synthetic Headache", category: "General Physical", isBuiltIn: false, sortOrder: 0
        )
        let start = date(year: 2026, month: 9, day: 5)
        let episodes = (1...30).map { index in
            SymptomEpisode(
                symptomDefinitionID: symptom.id, startDate: start.addingTimeInterval(TimeInterval(index) * 60),
                notes: "Symptom note number \(index)\nSecond line for symptom \(index)."
            )
        }
        let changes = episodes.map { SymptomChange(episodeID: $0.id, timestamp: $0.startDate, severity: 2) }
        let entries = SymptomReportEntry.entries(
            definitions: [symptom], episodes: Array(episodes.reversed()), changes: changes,
            checkIns: [], observations: []
        )

        let document = ReportPDFDocument.symptoms(entries: entries, dateRange: "Sep 5, 2026")
        XCTAssertEqual(document.title, "Symptom Report")
        XCTAssertEqual(document.dateRange, "Sep 5, 2026")
        let items = document.sections.flatMap(\.items)
        XCTAssertEqual(items.count, episodes.count)
        XCTAssertEqual(items.map(\.detail), episodes.map(\.notes))

        let export = try ReportPDFExporter.generate(document)
        defer { export.remove() }
        let pdf = try XCTUnwrap(PDFDocument(url: export.url))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        let rendered = try XCTUnwrap(pdf.string)
        XCTAssertTrue(rendered.contains(symptom.name))
        XCTAssertTrue(rendered.contains("Moderate"))
        for index in 1...episodes.count {
            XCTAssertTrue(rendered.contains("Second line for symptom \(index)."))
        }
    }

    @MainActor
    func testPDFExporterPaginatesLongReport() throws {
        let items = (1...160).map {
            ReportPDFItem(
                title: "Observation \($0)",
                detail: "A deliberately repeated report detail that must wrap and continue without being cut off."
            )
        }
        let document = ReportPDFDocument(
            title: "Pagination Test",
            dateRange: "Sep 1, 2026 - Sep 30, 2026",
            sections: [ReportPDFSection(title: "Detailed Appendix", items: items)]
        )

        let export = try ReportPDFExporter.generate(document)
        defer { export.remove() }
        let pdf = CGPDFDocument(export.url as CFURL)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: export.url.path)[.posixPermissions] as? Int, 0o600)

        XCTAssertNotNil(pdf)
        XCTAssertGreaterThan(pdf?.numberOfPages ?? 0, 1)
        XCTAssertEqual(pdf?.page(at: 1)?.getBoxRect(.mediaBox).width, 612)
        XCTAssertEqual(pdf?.page(at: 1)?.getBoxRect(.mediaBox).height, 792)
    }

    @MainActor
    func testShareActivityRemovesOnlyItsOwnCopyOnCompletionAndCancellation() throws {
        let temporary = try createExportFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = TemporaryShareExportStore(temporaryDirectory: temporary)
        let first = try store.write(Data("first".utf8), filename: "Same day.zip")
        let second = try store.write(Data("second".utf8), filename: "Same day.zip")
        XCTAssertNotEqual(first.url.deletingLastPathComponent(), second.url.deletingLastPathComponent())
        XCTAssertEqual(first.url.lastPathComponent, second.url.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: first.url), Data("first".utf8))
        XCTAssertEqual(try Data(contentsOf: second.url), Data("second".utf8))

        let firstActivity = TemporaryShareActivityView(export: first).makeActivityController()
        let complete = try XCTUnwrap(firstActivity.completionWithItemsHandler)
        complete(.copyToPasteboard, true, nil, nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.url.path))

        let secondActivity = TemporaryShareActivityView(export: second).makeActivityController()
        let cancel = try XCTUnwrap(secondActivity.completionWithItemsHandler)
        cancel(nil, false, nil, nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.url.deletingLastPathComponent().path))
    }

    @MainActor
    func testShareActivityTeardownAndUnpresentedExportBothCleanTheirFiles() throws {
        let temporary = try createExportFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = TemporaryShareExportStore(temporaryDirectory: temporary)
        let export = try store.write(Data("dismissed".utf8), filename: "Report.pdf")
        let view = TemporaryShareActivityView(export: export)
        let controller = view.makeActivityController()
        TemporaryShareActivityView.dismantleUIViewController(controller, coordinator: view.makeCoordinator())
        XCTAssertFalse(FileManager.default.fileExists(atPath: export.url.deletingLastPathComponent().path))

        var unpresented: TemporaryShareExport? = try store.write(Data("unpresented".utf8), filename: "Report.pdf")
        let directory = try XCTUnwrap(unpresented).url.deletingLastPathComponent()
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        unpresented = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testSharePurgeRemovesOnlyRecognizedAppTemporaryFiles() throws {
        let temporary = try createExportFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = TemporaryShareExportStore(temporaryDirectory: temporary)
        let managed = temporary.appendingPathComponent(TemporaryShareExportStore.directoryName, isDirectory: true)
        let abandoned = managed.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try Data("abandoned".utf8).write(to: abandoned.appendingPathComponent("Report.pdf"))

        let legacy = [
            "HealthJournal-2026-02-03.zip", "Psychiatry-Report-2026-02-03.pdf",
            "Primary-Care-Report-2026-02-03.pdf", "Complete-Report-2026-02-03.pdf",
        ]
        let retained = ["HealthJournal-2026-02-03.phjbackup", "Other-Report-2026-02-03.pdf", "HealthJournal-2026-02-03.zip.saved"]
        for filename in legacy + retained {
            try Data(filename.utf8).write(to: temporary.appendingPathComponent(filename))
        }
        let unrelatedDirectory = temporary.appendingPathComponent("HealthJournal-2026-02-04.zip", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelatedDirectory, withIntermediateDirectories: false)
        let symlink = managed.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: unrelatedDirectory)

        try store.purge()

        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
        for filename in legacy {
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.appendingPathComponent(filename).path))
        }
        for filename in retained {
            XCTAssertEqual(try Data(contentsOf: temporary.appendingPathComponent(filename)), Data(filename.utf8))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: symlink.path))
    }

    func testStartupRetryPreservesExportsCreatedDuringThisLaunch() throws {
        let temporary = try createExportFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = TemporaryShareExportStore(temporaryDirectory: temporary)
        let managed = temporary.appendingPathComponent(TemporaryShareExportStore.directoryName, isDirectory: true)
        let oldLaunch = managed.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let oldExport = oldLaunch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: oldExport, withIntermediateDirectories: true)
        try Data("old copy".utf8).write(to: oldExport.appendingPathComponent("Report.pdf"))
        let current = try store.write(Data("new copy".utf8), filename: "Report.pdf")

        try store.purge(preservingCurrentLaunch: true)

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldLaunch.path))
        XCTAssertEqual(try Data(contentsOf: current.url), Data("new copy".utf8))
        try store.purge()
        XCTAssertFalse(FileManager.default.fileExists(atPath: current.url.path))
    }

    private func createExportFixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    @MainActor
    func testEncryptedBackupRestoresOriginalDevelopmentState() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: DailyCheckIn.self,
            SymptomDefinition.self,
            DailySymptomObservation.self,
            SymptomEpisode.self,
            SymptomChange.self,
            Medication.self,
            MedicationDosePeriod.self,
            MedicationEvent.self,
            JournalEvent.self,
            PatientReportMarker.self,
            configurations: configuration
        )
        let context = container.mainContext
        let checkIn = DailyCheckIn(entryDate: date(year: 2026, month: 9, day: 10), notes: "Backed-up note")
        checkIn.mood = 4
        let symptom = SymptomDefinition(name: "Test Symptom", category: "General Physical", isBuiltIn: false, sortOrder: 0)
        let medication = Medication(name: "Development Medication")
        context.insert(checkIn)
        context.insert(symptom)
        context.insert(medication)
        context.insert(DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: symptom.id, severity: 2))
        context.insert(MedicationEvent(medicationID: medication.id, eventType: "lateDose", timestamp: checkIn.entryDate))
        context.insert(PatientReportMarker(recordType: "dailyCheckIn", recordID: checkIn.id))
        try context.save()

        let original = try BackupService.capture(from: context)
        let encrypted = try BackupService.encryptedData(for: original, password: "development-password")
        let validated = try BackupService.decryptAndValidate(encrypted, password: "development-password")
        XCTAssertEqual(validated.metadata.recordCount, original.metadata.recordCount)

        let later = DailyCheckIn(entryDate: date(year: 2026, month: 9, day: 11), notes: "Not in backup")
        checkIn.notes = "Changed after backup"
        context.insert(later)
        try context.save()

        try BackupService.restore(validated, into: context)
        let restored = try context.fetch(FetchDescriptor<DailyCheckIn>())
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.id, checkIn.id)
        XCTAssertEqual(restored.first?.notes, "Backed-up note")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailySymptomObservation>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MedicationEvent>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PatientReportMarker>()), 1)
    }

    @MainActor
    func testEncryptedBackupRejectsWrongPasswordAndTampering() throws {
        let backup = HealthJournalBackup(
            format: HealthJournalBackup.format,
            metadata: BackupMetadata(createdAt: .now, schemaVersion: HealthJournalBackup.schemaVersion,
                appVersion: "Test", recordCount: 0),
            checkIns: [], symptomDefinitions: [], observations: [], episodes: [], changes: [],
            medications: [], dosePeriods: [], medicationEvents: [], journalEvents: [], reportMarkers: []
        )

        XCTAssertThrowsError(try BackupService.encryptedData(for: backup, password: "short")) { error in
            guard case BackupError.passwordRequired = error else {
                return XCTFail("A short backup password must produce the specific password requirement error.")
            }
            XCTAssertEqual(
                error.localizedDescription,
                "Enter a backup password with at least 8 characters."
            )
        }

        let encrypted = try BackupService.encryptedData(for: backup, password: "correct-password")

        XCTAssertThrowsError(try BackupService.decryptAndValidate(encrypted, password: "wrong-password"))
        var altered = encrypted
        altered[altered.index(before: altered.endIndex)] ^= 1
        XCTAssertThrowsError(try BackupService.decryptAndValidate(altered, password: "correct-password"))
    }

    @MainActor
    func testMalformedBackupIsRejectedBeforeExistingDataChanges() throws {
        let timestamp = date(year: 2026, month: 9, day: 12)
        let invalid = HealthJournalBackup(
            format: HealthJournalBackup.format,
            metadata: BackupMetadata(createdAt: timestamp, schemaVersion: HealthJournalBackup.schemaVersion,
                appVersion: "Test", recordCount: 1),
            checkIns: [CheckInRecord(id: UUID(), entryDate: timestamp, createdAt: timestamp, modifiedAt: timestamp,
                mood: 99, anxiety: nil, energy: nil, irritability: nil, overwhelmed: nil, motivation: nil,
                functionalImpact: nil, mentalEffortTolerance: nil, notes: nil)],
            symptomDefinitions: [], observations: [], episodes: [], changes: [], medications: [], dosePeriods: [],
            medicationEvents: [], journalEvents: [], reportMarkers: []
        )
        let container = try integrityTestContainer()
        let context = container.mainContext
        context.insert(DailyCheckIn(entryDate: timestamp, notes: "Must remain"))
        try context.save()

        XCTAssertThrowsError(try BackupService.restore(invalid, into: context))
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailyCheckIn>()).first?.notes, "Must remain")
    }

    func testBackupAcceptsExplicitNoSymptomDailyObservation() throws {
        let timestamp = date(year: 2026, month: 9, day: 12)
        let checkInID = UUID(), symptomID = UUID()
        let backup = HealthJournalBackup(
            format: HealthJournalBackup.format,
            metadata: BackupMetadata(createdAt: timestamp, schemaVersion: HealthJournalBackup.schemaVersion,
                appVersion: "Test", recordCount: 3),
            checkIns: [CheckInRecord(id: checkInID, entryDate: timestamp, createdAt: timestamp, modifiedAt: timestamp,
                mood: nil, anxiety: nil, energy: nil, irritability: nil, overwhelmed: nil, motivation: nil,
                functionalImpact: nil, mentalEffortTolerance: nil, notes: nil)],
            symptomDefinitions: [SymptomDefinitionRecord(id: symptomID, name: "Headache", category: "Physical",
                isBuiltIn: true, isFavorite: true, sortOrder: 0, healthKitMappingIdentifier: nil, isActive: true)],
            observations: [ObservationRecord(id: UUID(), checkInID: checkInID, symptomDefinitionID: symptomID,
                severity: 0, createdAt: timestamp, modifiedAt: timestamp)],
            episodes: [], changes: [], medications: [], dosePeriods: [], medicationEvents: [], journalEvents: [],
            reportMarkers: []
        )

        XCTAssertNoThrow(try backup.validate())
    }

    @MainActor
    func testBackupRestoresRepeatedSymptomEntriesAndLegacyDetails() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let symptom = SymptomDefinition(
            name: "Synthetic Headache", category: "General Physical", isBuiltIn: false, sortOrder: 0
        )
        context.insert(symptom)

        let closedStart = date(year: 2026, month: 5, day: 20, hour: 8)
        let closedEnd = date(year: 2026, month: 5, day: 20, hour: 13)
        let closed = SymptomEpisode(
            symptomDefinitionID: symptom.id, startDate: closedStart, endDate: closedEnd, notes: "Legacy note"
        )
        let openStart = date(year: 2026, month: 6, day: 1, hour: 10)
        let open = SymptomEpisode(symptomDefinitionID: symptom.id, startDate: openStart)
        let laterChange = SymptomChange(
            episodeID: closed.id, timestamp: closedStart.addingTimeInterval(3600), severity: 3, note: "Legacy update"
        )
        context.insert(closed)
        context.insert(open)
        context.insert(SymptomChange(episodeID: closed.id, timestamp: closedStart, severity: 2))
        context.insert(SymptomChange(episodeID: open.id, timestamp: openStart, severity: 2))
        context.insert(laterChange)

        let morning = date(year: 2026, month: 9, day: 12, hour: 8)
        let evening = date(year: 2026, month: 9, day: 12, hour: 19)
        let firstEntry = SymptomEntryPersistence.create(
            in: context, symptomID: symptom.id, timestamp: morning, severity: 1, notes: "Morning"
        )
        let secondEntry = SymptomEntryPersistence.create(
            in: context, symptomID: symptom.id, timestamp: evening, severity: 3,
            notes: "Evening", patientMarkedForReport: true
        )
        try context.save()
        let legacyUpdateID = laterChange.id
        let episodeIDs = [closed.id, open.id, firstEntry.id, secondEntry.id]
        let snapshot = try BackupService.capture(from: context)
        let password = "synthetic-password"
        let data = try BackupService.encryptedData(for: snapshot, password: password)
        let decrypted = try BackupService.decryptAndValidate(data, password: password)

        let restoredStore = try integrityTestContainer()
        let restoredContext = restoredStore.mainContext
        try BackupService.restore(decrypted, into: restoredContext)
        let restored = try restoredContext.fetch(
            FetchDescriptor<SymptomEpisode>(sortBy: [SortDescriptor(\.startDate)])
        )
        XCTAssertEqual(restored.map(\.id), episodeIDs)
        XCTAssertEqual(restored.map(\.startDate), [closedStart, openStart, morning, evening])
        XCTAssertEqual(restored.map(\.endDate), [closedEnd, nil, nil, nil])
        XCTAssertEqual(restored.map(\.notes), ["Legacy note", nil, "Morning", "Evening"])
        XCTAssertEqual(restored.map(\.patientMarkedForReport), [false, false, false, true])
        XCTAssertTrue(restored.allSatisfy { $0.symptomDefinitionID == symptom.id })

        let restoredChanges = try restoredContext.fetch(
            FetchDescriptor<SymptomChange>(sortBy: [SortDescriptor(\.timestamp)])
        )
        XCTAssertEqual(restoredChanges.map(\.episodeID), [closed.id, closed.id, open.id, firstEntry.id, secondEntry.id])
        XCTAssertEqual(restoredChanges.map(\.timestamp), [closedStart, laterChange.timestamp, openStart, morning, evening])
        XCTAssertEqual(restoredChanges.map(\.severity), [2, 3, 2, 1, 3])
        let restoredLegacyUpdate = try XCTUnwrap(restoredChanges.first { $0.id == legacyUpdateID })
        XCTAssertEqual(restoredLegacyUpdate.note, "Legacy update")
    }

    func testLegacyRatingsAtSameTimeHaveConsistentInitialRating() {
        let timestamp = Date.now
        let entry = SymptomEpisode(symptomDefinitionID: UUID(), startDate: timestamp)
        let first = SymptomChange(episodeID: entry.id, timestamp: timestamp, severity: 1)
        let second = SymptomChange(episodeID: entry.id, timestamp: timestamp, severity: 3)
        let note = SymptomChange(episodeID: entry.id, timestamp: timestamp, severity: 2, note: "Update")
        XCTAssertEqual(entry.initialRating(in: [note, first])?.id, first.id)
        XCTAssertEqual(entry.initialRating(in: [first, second])?.id, entry.initialRating(in: [second, first])?.id)
    }

    func testDoseChangeRespectsCalendarDaysAndCannotInvertPreviousPeriod() {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: .now)
        let evening = day.addingTimeInterval(18 * 3600)
        let dose = MedicationDosePeriod(medicationID: UUID(), doseText: "5 mg",
            frequencyText: "Daily", startDate: evening)
        let sameDay = evening.addingTimeInterval(3600)
        XCTAssertNil(DataIntegrityRules.automaticDoseEnd(for: dose, before: sameDay))
        XCTAssertTrue(DataIntegrityRules.hasOverlappingDosePeriod(
            medicationID: dose.medicationID, start: sameDay, end: nil, periods: [dose]
        ))
        let nextMorning = evening.addingTimeInterval(12 * 3600)
        XCTAssertEqual(DataIntegrityRules.automaticDoseEnd(for: dose, before: nextMorning), evening)
        XCTAssertNil(dose.endDate)
    }

    func testOverlappingDoseRangesAreDetectedWithoutChangingRecords() {
        let start = date(year: 2026, month: 9, day: 1)
        let medicationID = UUID()
        let dose = MedicationDosePeriod(medicationID: medicationID, doseText: "5 mg", frequencyText: "Daily",
            startDate: start, endDate: start.addingTimeInterval(2 * 86_400))

        XCTAssertTrue(DataIntegrityRules.hasOverlappingDosePeriod(medicationID: medicationID,
            start: start.addingTimeInterval(86_400), end: nil, periods: [dose]))
        XCTAssertFalse(DataIntegrityRules.hasOverlappingDosePeriod(medicationID: medicationID,
            start: start.addingTimeInterval(2 * 86_400), end: nil, periods: [dose]))
        XCTAssertEqual(dose.doseText, "5 mg")
    }

    @MainActor
    func testArchivingReferencedCustomSymptomPreservesHistory() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let symptom = SymptomDefinition(name: "Custom", category: "Custom", isBuiltIn: false, sortOrder: 0)
        let episode = SymptomEpisode(symptomDefinitionID: symptom.id, startDate: .now)
        context.insert(symptom)
        context.insert(episode)
        try context.save()

        symptom.isActive = false
        try context.save()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SymptomDefinition>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SymptomEpisode>()), 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<SymptomEpisode>()).first?.symptomDefinitionID, symptom.id)
    }

    func testMigrationPlanContainsEveryReleasedSchemaInOrder() {
        XCTAssertEqual(HealthJournalMigrationPlan.schemas.count, 7)
        XCTAssertEqual(HealthJournalMigrationPlan.stages.count, 6)
        XCTAssertEqual(HealthJournalSchemaV1.versionIdentifier, Schema.Version(1, 0, 0))
        XCTAssertEqual(HealthJournalSchemaV7.versionIdentifier, Schema.Version(7, 0, 0))
    }

    @MainActor
    func testOriginalOnDiskSchemaMigratesWithoutLosingCheckIn() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PHJ-Migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("journal.store")
        let timestamp = date(year: 2026, month: 9, day: 12)
        let recordID = UUID()

        do {
            let oldSchema = Schema(versionedSchema: HealthJournalSchemaV1.self)
            let oldConfiguration = ModelConfiguration("MigrationTest", schema: oldSchema, url: storeURL)
            let oldContainer = try ModelContainer(for: oldSchema, configurations: oldConfiguration)
            let oldRecord = DailyCheckIn(entryDate: timestamp, notes: "Preserve through migration")
            oldRecord.id = recordID
            oldContainer.mainContext.insert(oldRecord)
            try oldContainer.mainContext.save()
        }

        let currentSchema = Schema(versionedSchema: HealthJournalSchemaV7.self)
        let currentConfiguration = ModelConfiguration("MigrationTest", schema: currentSchema, url: storeURL)
        let migratedContainer = try ModelContainer(for: currentSchema,
            migrationPlan: HealthJournalMigrationPlan.self, configurations: currentConfiguration)
        let migrated = try migratedContainer.mainContext.fetch(FetchDescriptor<DailyCheckIn>())

        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated.first?.id, recordID)
        XCTAssertEqual(migrated.first?.notes, "Preserve through migration")
    }

    @MainActor
    func testCurrentOnDiskStoreReopensWithEveryRecordTypeAndRelationshipID() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PHJ-Reopen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("journal.store")
        let schema = Schema(versionedSchema: HealthJournalSchemaV7.self)
        let checkInID = UUID()
        let symptomID = UUID()
        let episodeID = UUID()
        let medicationID = UUID()

        do {
            let configuration = ModelConfiguration("ReopenTest", schema: schema, url: storeURL)
            let container = try ModelContainer(
                for: schema,
                migrationPlan: HealthJournalMigrationPlan.self,
                configurations: configuration
            )
            let context = container.mainContext

            let checkIn = DailyCheckIn(entryDate: .now, notes: "Readable check-in")
            checkIn.id = checkInID
            let symptom = SymptomDefinition(
                name: "Readable Symptom", category: "Test", isBuiltIn: false, sortOrder: 0
            )
            symptom.id = symptomID
            let observation = DailySymptomObservation(
                checkInID: checkInID, symptomDefinitionID: symptomID, severity: 2
            )
            let episode = SymptomEpisode(
                symptomDefinitionID: symptomID, startDate: .now, notes: "Readable episode"
            )
            episode.id = episodeID
            let change = SymptomChange(episodeID: episodeID, timestamp: .now, severity: 3)
            let medication = Medication(name: "Readable Medication")
            medication.id = medicationID
            let dose = MedicationDosePeriod(
                medicationID: medicationID,
                doseText: "10 mg",
                frequencyText: "Daily",
                startDate: .now
            )
            let medicationEvent = MedicationEvent(
                medicationID: medicationID,
                eventType: "doseChanged",
                timestamp: .now,
                notes: "Readable medication event"
            )
            let journalEvent = JournalEvent(
                timestamp: .now,
                category: "other",
                notes: "Readable journal event"
            )
            let marker = PatientReportMarker(recordType: "dailyCheckIn", recordID: checkInID)

            context.insert(checkIn)
            context.insert(symptom)
            context.insert(observation)
            context.insert(episode)
            context.insert(change)
            context.insert(medication)
            context.insert(dose)
            context.insert(medicationEvent)
            context.insert(journalEvent)
            context.insert(marker)
            try context.save()
        }

        let reopenedConfiguration = ModelConfiguration("ReopenTest", schema: schema, url: storeURL)
        let reopenedContainer = try ModelContainer(
            for: schema,
            migrationPlan: HealthJournalMigrationPlan.self,
            configurations: reopenedConfiguration
        )
        let reopened = reopenedContainer.mainContext

        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<DailyCheckIn>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<SymptomDefinition>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<DailySymptomObservation>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<SymptomEpisode>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<SymptomChange>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<Medication>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<MedicationDosePeriod>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<MedicationEvent>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<JournalEvent>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<PatientReportMarker>()), 1)
        XCTAssertEqual(
            try reopened.fetch(FetchDescriptor<DailySymptomObservation>()).first?.checkInID,
            checkInID
        )
        XCTAssertEqual(
            try reopened.fetch(FetchDescriptor<SymptomChange>()).first?.episodeID,
            episodeID
        )
        XCTAssertEqual(
            try reopened.fetch(FetchDescriptor<MedicationDosePeriod>()).first?.medicationID,
            medicationID
        )
    }

    @MainActor
    func testJournalEventCreateEditAndDeletePreservesSymptomData() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: JournalEvent.self, SymptomDefinition.self,
            configurations: configuration
        )
        let context = container.mainContext
        let symptom = SymptomDefinition(
            name: "Word-Finding Difficulty",
            category: "Cognitive",
            isBuiltIn: false,
            sortOrder: 0
        )
        context.insert(symptom)

        let originalDate = date(year: 2026, month: 8, day: 30)
        let event = JournalEventPersistence.create(
            in: context,
            timestamp: originalDate,
            category: .work,
            impact: 2,
            notes: "Difficulty thinking of the right words",
            patientMarkedForReport: false
        )
        try context.save()

        var savedEvents = try context.fetch(FetchDescriptor<JournalEvent>())
        XCTAssertEqual(savedEvents.count, 1)
        XCTAssertEqual(savedEvents.first?.id, event.id)
        XCTAssertEqual(savedEvents.first?.notes, "Difficulty thinking of the right words")

        let editedDate = date(year: 2026, month: 9, day: 3)
        let modifiedAt = date(year: 2026, month: 9, day: 4)
        JournalEventPersistence.update(
            event,
            timestamp: editedDate,
            category: .medical,
            impact: 3,
            notes: "Updated journal details",
            patientMarkedForReport: true,
            modifiedAt: modifiedAt
        )
        try context.save()

        savedEvents = try context.fetch(FetchDescriptor<JournalEvent>())
        let edited = try XCTUnwrap(savedEvents.first)
        XCTAssertEqual(edited.id, event.id)
        XCTAssertEqual(edited.timestamp, editedDate)
        XCTAssertEqual(edited.category, JournalEventCategory.medical.rawValue)
        XCTAssertEqual(edited.impact, 3)
        XCTAssertEqual(edited.notes, "Updated journal details")
        XCTAssertTrue(edited.patientMarkedForReport)
        XCTAssertEqual(edited.modifiedAt, modifiedAt)

        JournalEventPersistence.delete(event, from: context)
        try context.save()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<JournalEvent>()), 0)
        let savedSymptoms = try context.fetch(FetchDescriptor<SymptomDefinition>())
        XCTAssertEqual(savedSymptoms.count, 1)
        XCTAssertEqual(savedSymptoms.first?.id, symptom.id)
        XCTAssertEqual(savedSymptoms.first?.name, "Word-Finding Difficulty")
    }

    @MainActor
    func testBackupWriteFailureDoesNotReportSuccessOrLeaveAFile() throws {
        let empty = HealthJournalBackup(
            format: HealthJournalBackup.format,
            metadata: BackupMetadata(createdAt: .now, schemaVersion: HealthJournalBackup.schemaVersion,
                appVersion: "Test", recordCount: 0),
            checkIns: [], symptomDefinitions: [], observations: [], episodes: [], changes: [], medications: [],
            dosePeriods: [], medicationEvents: [], journalEvents: [], reportMarkers: []
        )
        let encrypted = try BackupService.encryptedData(for: empty, password: "development-password")
        let missingParent = "PHJ-Missing-\(UUID().uuidString)/backup"

        XCTAssertThrowsError(try BackupService.writeVerifiedBackup(encrypted,
            password: "development-password", named: missingParent))
        XCTAssertFalse(FileManager.default.fileExists(atPath:
            FileManager.default.temporaryDirectory.appendingPathComponent(missingParent).path))
    }

    @MainActor
    func testPortableExportIncludesDocumentedJSONAndEscapedCategoryCSVs() throws {
        let exportedAt = date(year: 2026, month: 9, day: 12)
        let checkIn = CheckInRecord(
            id: UUID(), entryDate: exportedAt, createdAt: exportedAt, modifiedAt: exportedAt,
            mood: 4, anxiety: nil, energy: nil, irritability: nil, overwhelmed: nil,
            motivation: nil, functionalImpact: nil, mentalEffortTolerance: nil,
            notes: "Comma, quote \"and\nline break"
        )
        let snapshot = HealthJournalBackup(
            format: HealthJournalBackup.format,
            metadata: BackupMetadata(createdAt: exportedAt, schemaVersion: HealthJournalBackup.schemaVersion,
                appVersion: "Test", recordCount: 1),
            checkIns: [checkIn], symptomDefinitions: [], observations: [], episodes: [], changes: [],
            medications: [], dosePeriods: [], medicationEvents: [], journalEvents: [], reportMarkers: []
        )

        let files = try PortableExportService.makeFiles(from: snapshot, exportedAt: exportedAt)
        let paths = Set(files.map(\.path))
        XCTAssertEqual(files.count, 12)
        XCTAssertTrue(paths.contains("README.txt"))
        XCTAssertTrue(paths.contains("json/complete-export.json"))
        XCTAssertTrue(paths.contains("data/checkins.csv"))
        XCTAssertTrue(paths.contains("data/symptom-severity-changes.csv"))

        let jsonData = try XCTUnwrap(files.first { $0.path == "json/complete-export.json" }?.data)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(PortableExportDocument.self, from: jsonData)
        XCTAssertEqual(document.format, PortableExportDocument.format)
        XCTAssertEqual(document.formatVersion, 1)
        XCTAssertEqual(document.exportedAt, exportedAt)
        XCTAssertEqual(document.records.checkIns.first?.notes, checkIn.notes)

        let csvData = try XCTUnwrap(files.first { $0.path == "data/checkins.csv" }?.data)
        let csv = try XCTUnwrap(String(data: csvData, encoding: .utf8))
        XCTAssertTrue(csv.contains("\"Comma, quote \"\"and\nline break\""))
        let readme = try XCTUnwrap(String(data: try XCTUnwrap(files.first { $0.path == "README.txt" }?.data), encoding: .utf8))
        XCTAssertTrue(readme.contains("not encrypted"))
        XCTAssertTrue(readme.contains("does not contain Apple Health's raw database"))
    }

    @MainActor
    func testPortableExportReconstructsAllRecordTypesWithoutDroppingRelationships() throws {
        let timestamp = date(year: 2026, month: 9, day: 12)
        let checkInID = UUID(), symptomID = UUID(), observationID = UUID(), episodeID = UUID()
        let medicationID = UUID(), medicationEventID = UUID(), journalID = UUID()
        let snapshot = HealthJournalBackup(
            format: HealthJournalBackup.format,
            metadata: BackupMetadata(createdAt: timestamp, schemaVersion: HealthJournalBackup.schemaVersion,
                appVersion: "Test", recordCount: 12),
            checkIns: [CheckInRecord(id: checkInID, entryDate: timestamp, createdAt: timestamp, modifiedAt: timestamp,
                mood: 4, anxiety: 2, energy: 3, irritability: 1, overwhelmed: 2, motivation: 3,
                functionalImpact: 2, mentalEffortTolerance: 2, notes: "Original historical check-in note")],
            symptomDefinitions: [SymptomDefinitionRecord(id: symptomID, name: "Custom Aura", category: "Neurological",
                isBuiltIn: false, isFavorite: true, sortOrder: 42, healthKitMappingIdentifier: nil, isActive: true)],
            observations: [ObservationRecord(id: observationID, checkInID: checkInID, symptomDefinitionID: symptomID,
                severity: 2, createdAt: timestamp, modifiedAt: timestamp)],
            episodes: [EpisodeRecord(id: episodeID, symptomDefinitionID: symptomID, startDate: timestamp, endDate: nil,
                createdAt: timestamp, modifiedAt: timestamp, notes: "Episode note", patientMarkedForReport: true)],
            changes: [
                ChangeRecord(id: UUID(), episodeID: episodeID, timestamp: timestamp, severity: 1, note: "Started"),
                ChangeRecord(id: UUID(), episodeID: episodeID, timestamp: timestamp.addingTimeInterval(3600), severity: 3, note: "Worsened")
            ],
            medications: [MedicationRecord(id: medicationID, name: "Test Medication", notes: "Medication note",
                isActive: true, createdAt: timestamp, modifiedAt: timestamp)],
            dosePeriods: [
                DosePeriodRecord(id: UUID(), medicationID: medicationID, doseText: "5 mg", frequencyText: "Daily",
                    startDate: timestamp, endDate: timestamp.addingTimeInterval(86400), createdAt: timestamp, modifiedAt: timestamp),
                DosePeriodRecord(id: UUID(), medicationID: medicationID, doseText: "10 mg", frequencyText: "Daily",
                    startDate: timestamp.addingTimeInterval(86400), endDate: nil, createdAt: timestamp, modifiedAt: timestamp)
            ],
            medicationEvents: [MedicationEventRecord(id: medicationEventID, medicationID: medicationID,
                eventType: "doseChanged", timestamp: timestamp, notes: "Dose history note", createdAt: timestamp)],
            journalEvents: [JournalEventRecord(id: journalID, timestamp: timestamp, category: "Historical Note", impact: 3,
                notes: "Original imported historical text", patientMarkedForReport: true,
                createdAt: timestamp, modifiedAt: timestamp)],
            reportMarkers: [ReportMarkerRecord(id: UUID(), recordType: "dailyCheckIn", recordID: checkInID, createdAt: timestamp)]
        )

        let archive = try PortableExportService.createArchive(from: snapshot, exportedAt: timestamp)
        defer { archive.remove() }
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: archive.url.path)[.posixPermissions] as? Int, 0o600)
        let validated = try PortableExportService.validatedSnapshot(from: Data(contentsOf: archive.url))
        XCTAssertEqual(validated.calculatedRecordCount, 12)

        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: DailyCheckIn.self, SymptomDefinition.self, DailySymptomObservation.self, SymptomEpisode.self,
            SymptomChange.self, Medication.self, MedicationDosePeriod.self, MedicationEvent.self,
            JournalEvent.self, PatientReportMarker.self, configurations: configuration
        )
        let context = container.mainContext
        context.insert(DailyCheckIn(entryDate: timestamp.addingTimeInterval(172800), notes: "Must be replaced"))
        try context.save()

        try BackupService.restore(validated, into: context)

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyCheckIn>()), 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailyCheckIn>()).first?.notes, "Original historical check-in note")
        let restoredSymptom = try XCTUnwrap(context.fetch(FetchDescriptor<SymptomDefinition>()).first)
        XCTAssertEqual(restoredSymptom.id, symptomID)
        XCTAssertFalse(restoredSymptom.isBuiltIn)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailySymptomObservation>()).first?.symptomDefinitionID, symptomID)
        let restoredEpisode = try XCTUnwrap(context.fetch(FetchDescriptor<SymptomEpisode>()).first)
        XCTAssertEqual(restoredEpisode.symptomDefinitionID, symptomID)
        XCTAssertTrue(restoredEpisode.patientMarkedForReport)
        XCTAssertEqual(try context.fetch(FetchDescriptor<SymptomChange>()).filter { $0.episodeID == episodeID }.count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<MedicationDosePeriod>()).filter { $0.medicationID == medicationID }.count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<MedicationEvent>()).first?.id, medicationEventID)
        let restoredJournal = try XCTUnwrap(context.fetch(FetchDescriptor<JournalEvent>()).first)
        XCTAssertEqual(restoredJournal.notes, "Original imported historical text")
        XCTAssertTrue(restoredJournal.patientMarkedForReport)
        XCTAssertEqual(try context.fetch(FetchDescriptor<PatientReportMarker>()).first?.recordID, checkInID)
    }

    private func reportCheckIn(
        id: UUID = UUID(),
        day: Int,
        mood: Int? = nil,
        note: String? = nil,
        marked: Bool = false
    ) -> ReportSourceData.CheckIn {
        ReportSourceData.CheckIn(
            id: id,
            date: date(year: 2026, month: 9, day: day),
            mood: mood,
            anxiety: 2,
            energy: 3,
            irritability: 1,
            motivation: 3,
            functionalImpact: 2,
            mentalEffortTolerance: 2,
            notes: note,
            isMarkedForReport: marked
        )
    }

    @MainActor
    private func integrityTestContainer() throws -> ModelContainer {
        try ModelContainer(
            for: DailyCheckIn.self, SymptomDefinition.self, DailySymptomObservation.self, SymptomEpisode.self,
            SymptomChange.self, Medication.self, MedicationDosePeriod.self, MedicationEvent.self,
            JournalEvent.self, PatientReportMarker.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    private func reportSymptom(
        day: Int,
        name: String,
        category: String,
        severity: Int
    ) -> ReportSourceData.Symptom {
        ReportSourceData.Symptom(
            id: UUID(),
            date: date(year: 2026, month: 9, day: day),
            name: name,
            category: category,
            severity: severity,
            note: nil,
            isMarkedForReport: false
        )
    }

    private func reportEvent(day: Int, title: String) -> ReportSourceData.Event {
        ReportSourceData.Event(
            id: UUID(),
            date: date(year: 2026, month: 9, day: day),
            category: "Medication",
            title: title,
            detail: nil,
            isMarkedForReport: false
        )
    }

    private func date(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 0
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour
        ))!
    }
}
