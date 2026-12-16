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

    @MainActor
    func testSleepQuestionUsesSeparateExactPeriodsAndKeepsCoverageLabels() async {
        let current = StatisticsDateRange.thirtyDays(endingOn: sleepDate(18, 0), calendar: calendar)
        let history = await QuestionSleepHistory.load(current: current) { period in
            let value = period == current ? "8 hr · 30 days" : "7 hr · 4 days (partial history)"
            let metric = HealthMetricSummary(id: "sleep", section: "Sleep", label: "Average Sleep", value: value)
            return HealthKitSnapshot(startDate: period.start, endDate: period.end, metrics: [metric])
        }
        let source = ReportSourceData(checkIns: [], symptoms: [], events: [])
        func report(_ range: StatisticsDateRange, _ snapshot: HealthKitSnapshot?) -> ReportData {
            ReportDataEngine.generate(
                type: .complete, dateRange: range, source: source,
                authorizedHealthKitSnapshot: snapshot, calendar: calendar
            )
        }
        let payload = AIQuestionSummaryBuilder.payload(
            question: "Has my sleep changed?", current: report(current, history.current),
            previous: report(current.previousPeriod, history.previous), datasets: [.sleep], periodLabel: "Test"
        )
        XCTAssertEqual(payload.aggregates.map(\.value), ["8 hr · 30 days", "7 hr · 4 days (partial history)"])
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
    func testSleepHistoryWindowUsesLocalEveningAcrossDaylightSavingChanges() throws {
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))

        func localDate(month: Int, day: Int, hour: Int = 0) throws -> Date {
            try XCTUnwrap(localCalendar.date(from: DateComponents(
                year: 2026, month: month, day: day, hour: hour
            )))
        }

        for (month, transitionDay, hours) in [(3, 8, 23.0), (11, 1, 25.0)] {
            let dates = try StatisticsDateRange(
                start: localDate(month: month, day: transitionDay),
                end: localDate(month: month, day: transitionDay + 1)
            )
            let window = SleepHistory.window(for: dates, calendar: localCalendar)

            XCTAssertEqual(window.start, try localDate(month: month, day: transitionDay - 1, hour: 18))
            XCTAssertEqual(window.end, try localDate(month: month, day: transitionDay, hour: 18))
            XCTAssertEqual(window.end.timeIntervalSince(window.start), hours * 3_600)
        }
    }

    @MainActor
    func testSleepCoverageAcrossSkippedMidnight() async throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Santiago"))
        func day(_ number: Int) -> Date {
            local.startOfDay(for: local.date(from: DateComponents(year: 2026, month: 9, day: number, hour: 12))!)
        }
        let range = StatisticsDateRange.lastDays(2, endingOn: day(7), calendar: local)
        XCTAssertEqual(range.dayCount(calendar: local), 2)
        XCTAssertEqual(range.previousPeriod(calendar: local), StatisticsDateRange(start: day(4), end: day(6)))
        XCTAssertEqual(StatisticsDateRange.lastDays(1, endingOn: day(6), calendar: local).end, day(7))
        let answer = await SleepQuestionAnswer.load(range: range, now: day(9), calendar: local) { period in
            let values = period == range ? [day(6): 480.0, day(7): 480.0] : [day(4): 420.0, day(5): 420.0]
            return HealthComparisonSeries(values: values, limited: false)
        }
        XCTAssertTrue(answer.summary.contains("60 min longer"))
        XCTAssertTrue(answer.findings.allSatisfy { $0.detail.contains("2 of 2") })
    }

    func testPreviousPeriodPreservesCalendarDaysAcrossDaylightSavingChanges() throws {
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))

        for (month, transitionDay) in [(3, 8), (11, 1)] {
            let transitionStart = try XCTUnwrap(localCalendar.date(from: DateComponents(
                year: 2026, month: month, day: transitionDay
            )))
            let nextDay = try XCTUnwrap(localCalendar.date(byAdding: .day, value: 1, to: transitionStart))
            let secondNextDay = try XCTUnwrap(localCalendar.date(byAdding: .day, value: 2, to: transitionStart))
            let beforeTransition = try XCTUnwrap(localCalendar.date(byAdding: .day, value: -1, to: transitionStart))

            let transitionRange = StatisticsDateRange(start: transitionStart, end: nextDay)
            let followingRange = StatisticsDateRange(start: nextDay, end: secondNextDay)

            XCTAssertEqual(
                transitionRange.previousPeriod(calendar: localCalendar),
                StatisticsDateRange(start: beforeTransition, end: transitionStart)
            )
            XCTAssertEqual(followingRange.previousPeriod(calendar: localCalendar), transitionRange)
        }
    }

    @MainActor
    func testSleepHistoryCountsOneOvernightRecordAndMergesOverlappingStages() {
        let window = StatisticsDateRange(start: sleepDate(15, 18), end: sleepDate(16, 18))
        let samples = [
            sleepSample(.inBed, from: sleepDate(15, 21), to: sleepDate(16, 7)),
            sleepSample(.asleepCore, from: sleepDate(15, 22), to: sleepDate(16, 1)),
            sleepSample(.asleepDeep, from: sleepDate(16, 1), to: sleepDate(16, 3)),
            sleepSample(.asleepREM, from: sleepDate(16, 3), to: sleepDate(16, 6)),
            sleepSample(.asleepUnspecified, from: sleepDate(15, 22), to: sleepDate(16, 6)),
            sleepSample(.asleepDeep, from: sleepDate(16, 1), to: sleepDate(16, 3)),
            sleepSample(.awake, from: sleepDate(16, 6), to: sleepDate(16, 7))
        ]

        let result = SleepHistory(samples: Array(samples.reversed()), window: window, calendar: calendar)

        XCTAssertEqual(result.dayCount, 1)
        XCTAssertEqual(result.totalMinutes, 480)
        XCTAssertEqual(result.averageMinutes, 480)
        XCTAssertEqual(result.lastEnd, sleepDate(16, 6))
    }

    @MainActor
    func testSleepHistoryAveragesOnlyRecordedNightsAndRoundsEachStageForEachNight() {
        let window = StatisticsDateRange(start: sleepDate(15, 18), end: sleepDate(18, 18))
        let firstStart = sleepDate(15, 23)
        let firstEnd = firstStart.addingTimeInterval(30)
        let lastStart = sleepDate(17, 23)
        let lastEnd = lastStart.addingTimeInterval(90)
        let samples = [
            sleepSample(.asleepCore, from: firstStart, to: firstEnd),
            sleepSample(.asleepDeep, from: firstEnd, to: firstEnd.addingTimeInterval(30)),
            sleepSample(.asleepCore, from: lastStart, to: lastEnd)
        ]

        let result = SleepHistory(samples: samples, window: window, calendar: calendar)

        XCTAssertEqual(result.dayCount, 2)
        XCTAssertEqual(result.totalMinutes, 4)
        XCTAssertEqual(result.averageMinutes, 2)
        XCTAssertEqual(result.lastEnd, lastEnd)
    }

    @MainActor
    func testSleepHistoryClipsIntervalsToTheReadableWindow() throws {
        let requested = StatisticsDateRange(start: sleepDate(15, 18), end: sleepDate(16, 18))
        let window = try XCTUnwrap(HealthHistory.window(for: requested, earliest: sleepDate(16, 1)))
        let samples = [
            sleepSample(.asleepCore, from: sleepDate(15, 22), to: sleepDate(16, 6)),
            sleepSample(.asleepDeep, from: sleepDate(16, 17), to: sleepDate(16, 20)),
            sleepSample(.asleepCore, from: sleepDate(15, 20), to: window.start),
            sleepSample(.asleepREM, from: window.end, to: sleepDate(16, 21))
        ]

        let result = SleepHistory(samples: samples, window: window, calendar: calendar)

        XCTAssertEqual(result.dayCount, 1)
        XCTAssertEqual(result.totalMinutes, 360)
        XCTAssertEqual(result.lastEnd, window.end)
    }

    @MainActor
    func testSleepHistoryKeepsMissingAsleepDataMissing() {
        let window = StatisticsDateRange(start: sleepDate(15, 18), end: sleepDate(16, 18))
        let samples = [
            sleepSample(.inBed, from: sleepDate(15, 21), to: sleepDate(16, 6)),
            sleepSample(.awake, from: sleepDate(16, 5), to: sleepDate(16, 6))
        ]

        let result = SleepHistory(samples: samples, window: window, calendar: calendar)

        XCTAssertEqual(result.dayCount, 0)
        XCTAssertEqual(result.totalMinutes, 0)
        XCTAssertNil(result.averageMinutes)
        XCTAssertNil(result.lastEnd)
    }

    @MainActor
    func testHealthHistoryClampsReadWindowAndExcludesUnreachablePeriods() {
        let range = StatisticsDateRange(start: sleepDate(15, 0), end: sleepDate(18, 0))
        let earliest = sleepDate(16, 12)

        XCTAssertEqual(HealthHistory.window(for: range, earliest: nil), range)
        XCTAssertEqual(HealthHistory.window(for: range, earliest: sleepDate(14, 0)), range)
        XCTAssertEqual(HealthHistory.window(for: range, earliest: range.start), range)
        XCTAssertEqual(
            HealthHistory.window(for: range, earliest: earliest),
            StatisticsDateRange(start: earliest, end: range.end)
        )
        XCTAssertNil(HealthHistory.window(for: range, earliest: range.end))
        XCTAssertNil(HealthHistory.window(for: range, earliest: sleepDate(19, 0)))
    }

    @MainActor
    func testHealthHistoryKeepsOnlyFullyReadableCalendarDays() {
        for hour in [0, 18] {
            let range = StatisticsDateRange(start: sleepDate(15, hour), end: sleepDate(18, hour))
            let boundary = sleepDate(16, hour)

            XCTAssertEqual(HealthHistory.completeDays(for: range, earliest: nil, calendar: calendar), range)
            XCTAssertEqual(
                HealthHistory.completeDays(for: range, earliest: boundary, calendar: calendar),
                StatisticsDateRange(start: boundary, end: range.end)
            )
            XCTAssertEqual(
                HealthHistory.completeDays(
                    for: range, earliest: boundary.addingTimeInterval(0.5), calendar: calendar
                ),
                StatisticsDateRange(start: sleepDate(17, hour), end: range.end)
            )
            XCTAssertNil(HealthHistory.completeDays(
                for: range, earliest: sleepDate(17, hour).addingTimeInterval(1), calendar: calendar
            ))
        }
    }

    @MainActor
    func testHealthHistoryLookupFailureIsDifferentFromEmptyBounds() async throws {
        let failed = await HealthHistory.load { throw CocoaError(.fileReadUnknown) }
        XCTAssertNil(failed)
        let empty = await HealthHistory.load { [:] }
        XCTAssertTrue(try XCTUnwrap(empty).bounds.isEmpty)
    }

    @MainActor
    func testHealthHistoryChecksEachMetricAndPeriodIndependently() async {
        let steps = HKQuantityType(.stepCount)
        let heart = HKQuantityType(.restingHeartRate)
        let range = StatisticsDateRange(start: sleepDate(15, 0), end: sleepDate(18, 0))
        let history = HealthHistory(bounds: [steps: sleepDate(15, 12)])
        let current = await history.value(for: steps, in: range, daily: true) { allowed in
            XCTAssertEqual(allowed.start, self.sleepDate(16, 0))
            return "500"
        }
        let previous = await history.value(for: steps, in: range.previousPeriod, daily: true) { _ in
            XCTFail("Unavailable periods must skip the sample query")
            return "0"
        }
        let other = await history.value(for: heart, in: range) { allowed in
            XCTAssertEqual(allowed, range)
            return "60 bpm"
        }
        XCTAssertEqual(current, "500 (partial history)")
        XCTAssertNil(previous)
        XCTAssertEqual(other, "60 bpm")
    }

    @MainActor
    func testHealthHistoryLabelsPartialValuesAndPreservesMissingData() {
        let data = HealthDataAvailability(id: "sleepDays", label: "Sleep", count: 7, unit: .days, limited: true)
        XCTAssertEqual(data.valueText, "7 days (partial history)")
        XCTAssertEqual(HealthHistory.annotate("0 min", limited: true), "0 min (partial history)")
        XCTAssertEqual(HealthHistory.annotate("72 bpm", limited: false), "72 bpm")
        XCTAssertNil(HealthHistory.annotate(nil, limited: true))
        XCTAssertNil(HealthHistory.annotate(nil, limited: false))
    }

    @MainActor
    func testWeeklyHealthUsesWakeDateAndWeightsEachHeartRateDayOnce() throws {
        let sleep = SleepHistory(
            samples: [sleepSample(.asleepCore, from: sleepDate(15, 22), to: sleepDate(16, 6))],
            window: .init(start: sleepDate(14, 18), end: sleepDate(18, 18)), calendar: calendar
        )
        let health = WeeklyHealth.summarize(
            sleep: sleep, restingHeartRate: [
                .init(date: sleepDate(17, 8), beatsPerMinute: 80),
                .init(date: sleepDate(16, 9), beatsPerMinute: 50),
                .init(date: sleepDate(16, 11), beatsPerMinute: 70)
            ], sleepLimited: true, restingHeartRateLimited: false, calendar: calendar
        )
        let nights = try XCTUnwrap(health.metrics.first { $0.id == "sleep" })
        XCTAssertTrue(nights.limited)
        XCTAssertEqual(nights.days.map(\.date), [sleepDate(16, 0)])
        XCTAssertEqual(nights.value, "8 hr 0 min")
        let heart = try XCTUnwrap(health.metrics.first { $0.id == "restingHR" })
        XCTAssertFalse(heart.limited)
        XCTAssertEqual(heart.days.map(\.date), [sleepDate(16, 0), sleepDate(17, 0)])
        XCTAssertEqual(heart.value, 70.0.formatted(.number.precision(.fractionLength(1))) + " bpm")
    }

    func testWeeklyComparisonNeedsTwoFullWeeksOfTheSameMeasurement() throws {
        func readings(_ count: Int, limited: Bool = false, offset: Int = 0) -> WeeklyHealth {
            let samples = (0..<count).map { index in
                WeeklyHealth.DatedHeartRate(date: sleepDate(8 + offset + index, 8), beatsPerMinute: 65)
            }
            return WeeklyHealth.summarize(
                sleep: nil, restingHeartRate: samples, sleepLimited: false,
                restingHeartRateLimited: limited, calendar: calendar
            )
        }
        XCTAssertTrue(readings(0).metrics.isEmpty)
        let current = try XCTUnwrap(readings(7, offset: 7).metrics.first)
        XCTAssertNotNil(current.comparablePrevious(in: readings(7)))
        XCTAssertNil(current.comparablePrevious(in: readings(6)))
        XCTAssertNil(current.comparablePrevious(in: readings(7, limited: true)))
        XCTAssertNil(readings(6, offset: 7).metrics.first?.comparablePrevious(in: readings(7)))
        XCTAssertNil(readings(7, limited: true, offset: 7).metrics.first?.comparablePrevious(in: readings(7)))
    }

    @MainActor
    func testExpandedHealthMetricsUseExpectedHealthKitTypesAndUnits() {
        let rate = HKUnit.count().unitDivided(by: .minute())
        let oxygenPerKilogramMinute = HKUnit.literUnit(with: .milli)
            .unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        let expected: [(ExpandedMetric, HKQuantityTypeIdentifier, HKUnit)] = [
            (.steadiness, .appleWalkingSteadiness, .percent()),
            (.falls, .numberOfTimesFallen, .count()),
            (.walkDistance, .sixMinuteWalkTestDistance, .meter()),
            (.cardioFitness, .vo2Max, oxygenPerKilogramMinute),
            (.recovery, .heartRateRecoveryOneMinute, rate)
        ]

        XCTAssertEqual(Set(ExpandedMetric.allCases), Set(expected.map { $0.0 }))
        for (metric, identifier, unit) in expected {
            XCTAssertEqual(metric.type.identifier, identifier.rawValue)
            XCTAssertEqual(metric.unit, unit)
        }
    }

    @MainActor
    func testExpandedHealthFormatsMeasurementsInTheirDisplayUnits() {
        let decimal = { (value: Double) in value.formatted(.number.precision(.fractionLength(0...1))) }

        XCTAssertEqual(ExpandedMetric.steadiness.format(0.835), decimal(83.5) + "%")
        XCTAssertEqual(ExpandedMetric.walkDistance.format(432.5), decimal(432.5) + " m")
        XCTAssertEqual(ExpandedMetric.cardioFitness.format(34.5), decimal(34.5) + " mL/kg/min")
        XCTAssertEqual(ExpandedMetric.recovery.format(18.5), decimal(18.5) + " bpm")
        XCTAssertEqual(ExpandedMetric.falls.format(1), "1 fall")
        XCTAssertEqual(ExpandedMetric.falls.format(2), "2 falls")
    }

    @MainActor
    func testExpandedFallsShowDistinctDatedSamplesWithoutAddingThemTogether() {
        let start = date(year: 2026, month: 9, day: 15)
        let end = date(year: 2026, month: 9, day: 19)
        let first = expandedSample(.numberOfTimesFallen, unit: .count(), value: 1, start: start)
        let laterDate = date(year: 2026, month: 9, day: 17, hour: 12)
        let later = expandedSample(.numberOfTimesFallen, unit: .count(), value: 2, start: laterDate)
        let steps = expandedSample(.stepCount, unit: .count(), value: 3, start: laterDate)
        let history = ExpandedHistory.from(
            samples: [first, later, later, steps], metric: .falls,
            range: .init(start: start, end: end), now: end
        )

        XCTAssertFalse(history.limited)
        XCTAssertEqual(history.readings.map(\.id), [later.uuid, first.uuid])
        XCTAssertEqual(history.readings.map(\.date), [laterDate, start])
        XCTAssertEqual(history.readings.map(\.value), ["2 falls", "1 fall"])
    }

    @MainActor
    func testExpandedHistoryHonorsSampleStartCutoffExclusiveEndAndInclusiveNow() {
        let start = date(year: 2026, month: 9, day: 15)
        let cutoff = date(year: 2026, month: 9, day: 16, hour: 12)
        let now = date(year: 2026, month: 9, day: 18, hour: 12)
        let end = date(year: 2026, month: 9, day: 19)
        let range = StatisticsDateRange(start: start, end: end)
        let overlapping = expandedSample(
            .sixMinuteWalkTestDistance, unit: .meter(), value: 230,
            start: cutoff.addingTimeInterval(-60), end: cutoff.addingTimeInterval(60)
        )
        let beginning = expandedSample(.sixMinuteWalkTestDistance, unit: .meter(), value: 300, start: cutoff)
        let current = expandedSample(.sixMinuteWalkTestDistance, unit: .meter(), value: 400, start: now)
        let future = expandedSample(
            .sixMinuteWalkTestDistance, unit: .meter(), value: 500, start: now.addingTimeInterval(60)
        )
        let atEnd = expandedSample(.sixMinuteWalkTestDistance, unit: .meter(), value: 600, start: end)

        let history = ExpandedHistory.from(
            samples: [future, beginning, overlapping, current, atEnd], metric: .walkDistance,
            range: range, earliest: cutoff, now: now
        )
        XCTAssertTrue(history.limited)
        XCTAssertEqual(history.readings.map(\.date), [now, cutoff])

        let past = ExpandedHistory.from(
            samples: [current, atEnd], metric: .walkDistance,
            range: range, earliest: start, now: end
        )
        XCTAssertFalse(past.limited)
        XCTAssertEqual(past.readings.map(\.date), [now])
    }

    @MainActor
    func testExpandedHistoryKeepsMissingMeasurementsEmptyWithAndWithoutHistoryLimits() {
        let start = date(year: 2026, month: 9, day: 15)
        let end = date(year: 2026, month: 9, day: 19)
        let range = StatisticsDateRange(start: start, end: end)
        let sample = expandedSample(.vo2Max, unit: ExpandedMetric.cardioFitness.unit, value: 35, start: start)

        let empty = ExpandedHistory.from(samples: [], metric: .cardioFitness, range: range, now: end)
        XCTAssertFalse(empty.limited)
        XCTAssertTrue(empty.readings.isEmpty)

        let inaccessible = ExpandedHistory.from(
            samples: [sample], metric: .cardioFitness, range: range, earliest: end, now: end
        )
        XCTAssertTrue(inaccessible.limited)
        XCTAssertTrue(inaccessible.readings.isEmpty)
    }

    @MainActor
    func testComparisonHealthUsesDayAveragesAndKeepsMissingDaysAbsent() throws {
        let range = StatisticsDateRange(start: sleepDate(15, 0), end: sleepDate(19, 0))
        let readings = [
            expandedSample(.appleWalkingSteadiness, unit: .percent(), value: 0.5, start: range.start),
            expandedSample(.appleWalkingSteadiness, unit: .percent(), value: 0.75, start: sleepDate(15, 16)),
            expandedSample(.appleWalkingSteadiness, unit: .percent(), value: 0.25, start: sleepDate(17, 12)),
            expandedSample(.appleWalkingSteadiness, unit: .percent(), value: 1, start: range.end),
            expandedSample(.appleWalkingSteadiness, unit: .percent(), value: 1, start: sleepDate(14, 23)),
            expandedSample(.stepCount, unit: .count(), value: 300, start: sleepDate(16, 12))
        ]

        let days = HealthComparisonSeries.dailyAverages(
            samples: readings, metric: .walkingSteadiness, in: range, calendar: calendar
        )

        XCTAssertEqual(Set(days.keys), Set([sleepDate(15, 0), sleepDate(17, 0)]))
        XCTAssertEqual(try XCTUnwrap(days[sleepDate(15, 0)]), 62.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(days[sleepDate(17, 0)]), 25, accuracy: 0.001)
    }

    @MainActor
    func testComparisonUsesOnlyTheCompletionDayOfAnIntervalReading() {
        let range = StatisticsDateRange(start: sleepDate(15, 0), end: sleepDate(19, 0))
        let samples = [
            expandedSample(.appleWalkingSteadiness, unit: .percent(), value: 0.5,
                           start: sleepDate(10, 9), end: sleepDate(17, 9)),
            expandedSample(.appleWalkingSteadiness, unit: .percent(), value: 0.75,
                           start: sleepDate(16, 9), end: sleepDate(23, 9)),
            expandedSample(.appleWalkingSteadiness, unit: .percent(), value: 0.25,
                           start: sleepDate(18, 8), end: range.end)
        ]
        let days = HealthComparisonSeries.dailyAverages(
            samples: samples, metric: .walkingSteadiness, in: range, calendar: calendar
        )
        XCTAssertEqual(days, [sleepDate(17, 0): 50])
        let limited = HealthComparisonSeries.dailyAverages(
            samples: samples, metric: .walkingSteadiness, in: range, earliest: range.start, calendar: calendar
        )
        XCTAssertTrue(limited.isEmpty)
    }

    @MainActor
    func testComparisonHealthOmitsDaysWhichHistoryAccessCutsInHalf() {
        let range = StatisticsDateRange(start: sleepDate(15, 0), end: sleepDate(19, 0))
        let remaining = StatisticsDateRange(start: sleepDate(17, 0), end: range.end)
        let partial = HealthComparisonSeries.window(
            for: .steps, in: range, earliest: sleepDate(16, 12), calendar: calendar
        )
        let fullyUnavailable = HealthComparisonSeries.window(
            for: .restingHeartRate, in: range, earliest: range.end, calendar: calendar
        )
        let complete = HealthComparisonSeries.window(
            for: .walkingSpeed, in: range, earliest: range.start, calendar: calendar
        )

        XCTAssertEqual(partial, remaining)
        XCTAssertNil(fullyUnavailable)
        XCTAssertEqual(complete, range)
    }

    @MainActor
    func testComparisonSleepUsesPriorEveningAndStopsCountingAtNoon() throws {
        let range = StatisticsDateRange(start: sleepDate(15, 0), end: sleepDate(19, 0))
        let window = try XCTUnwrap(HealthComparisonSeries.window(
            for: .sleep, in: range, earliest: sleepDate(14, 18), calendar: calendar
        ))
        XCTAssertEqual(window, StatisticsDateRange(start: sleepDate(14, 18), end: sleepDate(18, 18)))
        let clippedWindow = HealthComparisonSeries.window(
            for: .sleep, in: range, earliest: sleepDate(14, 23), calendar: calendar
        )
        XCTAssertEqual(clippedWindow?.start, sleepDate(15, 18))

        let sleep = HealthComparisonSeries.priorNightSleep(samples: [
            sleepSample(.asleepUnspecified, from: sleepDate(14, 23), to: sleepDate(15, 6)),
            sleepSample(.asleepCore, from: sleepDate(15, 0), to: sleepDate(15, 4)),
            sleepSample(.awake, from: sleepDate(15, 7), to: sleepDate(15, 8)),
            sleepSample(.asleepCore, from: sleepDate(15, 11), to: sleepDate(15, 13)),
            sleepSample(.asleepCore, from: sleepDate(16, 13), to: sleepDate(16, 16)),
            sleepSample(.asleepDeep, from: sleepDate(16, 22), to: sleepDate(17, 6))
        ], in: window, calendar: calendar)

        XCTAssertEqual(sleep, [sleepDate(15, 0): 480, sleepDate(17, 0): 480])
    }

    private func expandedSample(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        value: Double,
        start: Date,
        end: Date? = nil
    ) -> HKQuantitySample {
        HKQuantitySample(
            type: HKQuantityType(identifier), quantity: HKQuantity(unit: unit, doubleValue: value),
            start: start, end: end ?? start, metadata: nil
        )
    }

    @MainActor
    func testRecoveryHealthKeepsFailuresAndPermissionLimitsSeparate() async {
        let periods = RecoveryPeriods(days: 1, endingBefore: sleepDate(18, 0), calendar: calendar)
        let limited = await RecoveryHealth.load(periods: periods, calendar: calendar) { range in
            let recent = range == periods.current
            return HealthComparisonSeries(values: [range.start: recent ? 2 : 1], limited: !recent)
        }
        XCTAssertEqual(limited.current, .available)
        XCTAssertEqual(limited.previous, .limited)
        XCTAssertNil(RecoveryHealth.change(for: limited.series, current: limited.current, previous: limited.previous))
        let partial = await RecoveryHealth.load(periods: periods, calendar: calendar) { range in
            if range == periods.previous { throw HealthComparisonError.unavailable }
            return HealthComparisonSeries(values: [range.start: 2.4, periods.previous.start: 1.8], limited: false)
        }
        XCTAssertEqual(partial.series.currentMean, 2.4)
        XCTAssertEqual(partial.previous, .unavailable)
        XCTAssertNil(partial.series.previousMean)
        XCTAssertNil(partial.series.change)
    }

    @MainActor
    func testRecoveryEmptyPeriodsKeepSeparateHealthStatuses() async {
        let periods = RecoveryPeriods(days: 7, endingBefore: sleepDate(18, 0), calendar: calendar)
        let empty = await RecoveryHealth.load(periods: periods, calendar: calendar) { range in
            HealthComparisonSeries(values: [:], limited: range == periods.previous)
        }
        XCTAssertTrue(empty.series.current.isEmpty && empty.series.previous.isEmpty)
        XCTAssertEqual(empty.current.emptyLabel, "No data")
        XCTAssertEqual(empty.previous.emptyLabel, "Limited history")
        XCTAssertEqual(RecoveryHealth.Coverage(nil).emptyLabel, "Unavailable")
    }

    @MainActor
    func testRecoveryIncludesAfternoonSleepWithoutChangingPriorNightComparisons() {
        let samples = [
            sleepSample(.asleepCore, from: sleepDate(15, 22), to: sleepDate(16, 6)),
            sleepSample(.asleepUnspecified, from: sleepDate(16, 14), to: sleepDate(16, 15)),
            sleepSample(.asleepDeep, from: sleepDate(16, 14), to: sleepDate(16, 15))
        ]
        let window = StatisticsDateRange(start: sleepDate(15, 18), end: sleepDate(16, 18))
        let recovery = HealthComparisonSeries.sleepValues(
            samples: samples, in: window, priorNightOnly: false, calendar: calendar
        )
        XCTAssertEqual(recovery, [sleepDate(16, 0): 540])
        let comparison = HealthComparisonSeries.priorNightSleep(samples: samples, in: window, calendar: calendar)
        XCTAssertEqual(comparison, [sleepDate(16, 0): 480])
    }

    private func sleepDate(_ day: Int, _ hour: Int) -> Date {
        date(year: 2026, month: 9, day: day, hour: hour)
    }

    private func sleepSample(
        _ stage: HKCategoryValueSleepAnalysis,
        from start: Date,
        to end: Date
    ) -> HKCategorySample {
        HKCategorySample(
            type: HKCategoryType(.sleepAnalysis),
            value: stage.rawValue,
            start: start,
            end: end,
            metadata: nil
        )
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

    func testWeeklyInsightsWeeksUseCompletedCalendarDaysAcrossDaylightSaving() throws {
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))

        for (month, endingDay, expectedHours) in [(3, 11, 167.0), (11, 4, 169.0)] {
            let now = try XCTUnwrap(localCalendar.date(from: DateComponents(
                year: 2026, month: month, day: endingDay, hour: 16
            )))
            let today = localCalendar.startOfDay(for: now)
            let oneWeekAgo = try XCTUnwrap(localCalendar.date(byAdding: .day, value: -7, to: today))
            let twoWeeksAgo = try XCTUnwrap(localCalendar.date(byAdding: .day, value: -14, to: today))
            let weeks = WeeklyInsights.weeks(endingBefore: now, calendar: localCalendar)

            XCTAssertEqual(weeks.current, .init(start: oneWeekAgo, end: today))
            XCTAssertEqual(weeks.previous, .init(start: twoWeeksAgo, end: oneWeekAgo))
            XCTAssertEqual(weeks.current.end.timeIntervalSince(weeks.current.start), expectedHours * 3_600)
            XCTAssertFalse(weeks.current.contains(now))
            XCTAssertFalse(weeks.previous.contains(weeks.current.start))
        }
    }

    func testWeeklyInsightsRestoresMidnightBeforeALocalClockJumpAtMidnight() throws {
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try XCTUnwrap(localCalendar.date(from: DateComponents(year: 2018, month: 11, day: 11, hour: 12)))
        let weeks = WeeklyInsights.weeks(endingBefore: now, calendar: localCalendar)

        XCTAssertEqual(
            localCalendar.dateComponents([.month, .day, .hour], from: weeks.current.start),
            DateComponents(month: 11, day: 4, hour: 1)
        )
        XCTAssertEqual(
            localCalendar.dateComponents([.month, .day, .hour], from: weeks.previous.start),
            DateComponents(month: 10, day: 28, hour: 0)
        )
        XCTAssertEqual(weeks.previous.end, weeks.current.start)
    }

    @MainActor
    func testWeeklyInsightsCountsDistinctSymptomDaysAndKeepsEachSupportingEntry() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let week = WeeklyInsights.weeks(endingBefore: sleepDate(15, 12), calendar: calendar).current
        let headache = SymptomDefinition(
            name: "Synthetic Headache", category: "General Physical", isBuiltIn: false, sortOrder: 0
        )
        let nausea = SymptomDefinition(
            name: "Synthetic Nausea", category: "General Physical", isBuiltIn: false, sortOrder: 1
        )
        let legacy = SymptomEpisode(
            symptomDefinitionID: headache.id, startDate: sleepDate(7, 8), endDate: sleepDate(10, 18)
        )
        let legacyInitial = SymptomChange(episodeID: legacy.id, timestamp: legacy.startDate, severity: 2)
        let legacyUpdate = SymptomChange(episodeID: legacy.id, timestamp: week.start, severity: 3)
        let todayUpdate = SymptomChange(episodeID: legacy.id, timestamp: week.end, severity: 3)
        let first = SymptomEntryPersistence.create(
            in: context, symptomID: headache.id, timestamp: sleepDate(8, 11), severity: 1
        )
        let repeated = SymptomEntryPersistence.create(
            in: context, symptomID: headache.id, timestamp: sleepDate(8, 17), severity: 2
        )
        let checkIn = DailyCheckIn(entryDate: sleepDate(10, 9), notes: "Synthetic general check-in note")
        let zeroCheckIn = DailyCheckIn(entryDate: sleepDate(11, 7))
        let dailyHeadache = DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: headache.id, severity: 3)
        let dailyNausea = DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: nausea.id, severity: 1)
        let zeroNausea = DailySymptomObservation(checkInID: zeroCheckIn.id, symptomDefinitionID: nausea.id, severity: 0)

        let summary = WeeklyInsights(
            range: week, definitions: [nausea, headache], episodes: [repeated, legacy, first],
            changes: [legacyInitial, legacyUpdate, todayUpdate] + (try context.fetch(FetchDescriptor<SymptomChange>())),
            checkIns: [zeroCheckIn, checkIn], observations: [dailyHeadache, dailyNausea, zeroNausea],
            medicationEvents: [], calendar: calendar
        )

        XCTAssertEqual(summary.range, week)
        XCTAssertEqual(summary.symptomDays, 2)
        XCTAssertEqual(summary.symptoms.map(\.id), [headache.id, nausea.id])
        let headacheSummary = try XCTUnwrap(summary.symptoms.first)
        XCTAssertEqual(headacheSummary.days, 2)
        XCTAssertEqual(headacheSummary.averageSeverity, 2.25)
        XCTAssertEqual(headacheSummary.ratingCount, 4)
        XCTAssertEqual(headacheSummary.entries.map(\.source), [.update, .log, .log, .checkIn])
        XCTAssertEqual(headacheSummary.entries.map(\.id), [
            "update-\(legacyUpdate.id)", "log-\(first.id)", "log-\(repeated.id)", "daily-\(dailyHeadache.id)"
        ])
        XCTAssertNil(headacheSummary.entries.last?.notes)
        let nauseaSummary = try XCTUnwrap(summary.symptoms.last)
        XCTAssertEqual(nauseaSummary.days, 1)
        XCTAssertEqual(nauseaSummary.entries.map(\.id), ["daily-\(dailyNausea.id)"])
    }

    func testWeeklyInsightsKeepsUnratedLogsWithoutInferringSymptomDuration() throws {
        let week = WeeklyInsights.weeks(endingBefore: sleepDate(15, 12), calendar: calendar).current
        let symptom = SymptomDefinition(
            name: "Synthetic Dizziness", category: "General Physical", isBuiltIn: false, sortOrder: 0
        )
        let earlier = SymptomEpisode(symptomDefinitionID: symptom.id, startDate: sleepDate(7, 8))
        let unrated = SymptomEpisode(symptomDefinitionID: symptom.id, startDate: sleepDate(9, 8))

        let summary = WeeklyInsights(
            range: week, definitions: [symptom], episodes: [earlier, unrated],
            changes: [SymptomChange(episodeID: earlier.id, timestamp: earlier.startDate, severity: 3)],
            checkIns: [], observations: [], medicationEvents: [], calendar: calendar
        )
        let recorded = try XCTUnwrap(summary.symptoms.first)
        XCTAssertEqual(summary.symptomDays, 1)
        XCTAssertEqual(recorded.days, 1)
        XCTAssertNil(recorded.averageSeverity)
        XCTAssertEqual(recorded.ratingCount, 0)
        XCTAssertEqual(recorded.entries.map(\.id), ["log-\(unrated.id)"])
        XCTAssertNil(recorded.entries.first?.severity)
    }

    func testWeeklyInsightsUsesRatedCheckInDaysForMentalEffort() {
        let week = WeeklyInsights.weeks(endingBefore: sleepDate(15, 12), calendar: calendar).current
        func checkIn(day: Int, hour: Int = 12, rating: Int?) -> DailyCheckIn {
            let checkIn = DailyCheckIn(entryDate: sleepDate(day, hour))
            checkIn.mentalEffortTolerance = rating
            return checkIn
        }
        let normal = checkIn(day: 8, rating: 0)
        let absent = checkIn(day: 9, rating: nil)
        let someDifficulty = checkIn(day: 10, rating: 1)
        let significant = checkIn(day: 11, hour: 9, rating: 2)
        let sameDayStopped = checkIn(day: 11, hour: 17, rating: 3)
        let stopped = checkIn(day: 14, rating: 3)
        let today = checkIn(day: 15, hour: 0, rating: 3)
        let previous = checkIn(day: 7, rating: 3)
        let summary = WeeklyInsights(
            range: week, definitions: [], episodes: [], changes: [],
            checkIns: [stopped, sameDayStopped, today, previous, absent, someDifficulty, significant, normal],
            observations: [], medicationEvents: [], calendar: calendar
        )

        XCTAssertEqual(Set(summary.mentalEffort.map(\.id)), Set([
            normal.id, someDifficulty.id, significant.id, sameDayStopped.id, stopped.id
        ]))
        XCTAssertEqual(summary.difficultDays, 2)
        XCTAssertEqual(summary.symptomDays, 0)
        XCTAssertTrue(summary.symptoms.isEmpty)
    }

    func testWeeklyInsightsIncludesOnlyExplicitMedicationChangesInTheWeek() {
        let week = WeeklyInsights.weeks(endingBefore: sleepDate(15, 12), calendar: calendar).current
        let medication = Medication(name: "Synthetic Medication")
        func event(_ type: String, day: Int, hour: Int = 12) -> MedicationEvent {
            MedicationEvent(medicationID: medication.id, eventType: type, timestamp: sleepDate(day, hour))
        }
        let started = event("medicationStarted", day: 8, hour: 0)
        let changed = event("doseChanged", day: 11)
        let stopped = event("medicationStopped", day: 14, hour: 23)
        let otherEvents = [
            event("missedDose", day: 8), event("lateDose", day: 9), event("prnDose", day: 10),
            event("suspectedSideEffect", day: 11), event("doseChanged", day: 7),
            event("medicationStopped", day: 15, hour: 0)
        ]
        let summary = WeeklyInsights(
            range: week, definitions: [], episodes: [], changes: [], checkIns: [],
            observations: [], medicationEvents: [stopped, started, changed] + otherEvents, calendar: calendar
        )

        XCTAssertEqual(Set(summary.medicationChanges.map(\.id)), Set([started.id, changed.id, stopped.id]))
        XCTAssertTrue(summary.mentalEffort.isEmpty)
        XCTAssertEqual(summary.difficultDays, 0)
    }

    @MainActor
    func testHealthComparisonPairsOnlyRecordedDaysAndRetainsExplicitZero() throws {
        let symptom = SymptomDefinition(name: "Synthetic Headache", category: "Physical", isBuiltIn: false, sortOrder: 0)
        let range = StatisticsDateRange(start: sleepDate(8, 0), end: sleepDate(15, 0))
        let zero = DailyCheckIn(entryDate: sleepDate(8, 12))
        let positive = DailyCheckIn(entryDate: sleepDate(10, 12))
        let missingHealth = DailyCheckIn(entryDate: sleepDate(12, 12))
        let outside = DailyCheckIn(entryDate: range.end)
        let observations = [
            DailySymptomObservation(checkInID: zero.id, symptomDefinitionID: symptom.id, severity: 0),
            DailySymptomObservation(checkInID: positive.id, symptomDefinitionID: symptom.id, severity: 3),
            DailySymptomObservation(checkInID: missingHealth.id, symptomDefinitionID: symptom.id, severity: 1),
            DailySymptomObservation(checkInID: outside.id, symptomDefinitionID: symptom.id, severity: 2)
        ]
        let healthValues: [Date: Double] = [
            range.start: 0,
            sleepDate(9, 0): 1_000,
            sleepDate(10, 0): 2_000,
            range.end: 3_000
        ]

        let result = ComparisonEngine(
            outcome: .symptom(symptom.id), factor: .health(.steps), range: range,
            checkIns: [zero, positive, missingHealth, outside], observations: observations,
            episodes: [], changes: [], events: [], medicationEvents: [],
            healthValues: healthValues, calendar: calendar
        )

        XCTAssertEqual(result.outcomeDayCount, 3)
        XCTAssertEqual(result.pairs.map(\.date), [sleepDate(10, 0), range.start])
        XCTAssertEqual(result.pairs.map(\.outcome), [3, 0])
        XCTAssertEqual(result.pairs.map(\.factorValue), [2_000, 0])
        XCTAssertEqual(result.groups.map(\.count), [1, 1])
        XCTAssertEqual(result.groups.map(\.mean), [0, 3])
    }

    @MainActor
    func testComparisonUsesPeakSymptomRatingsAndKeepsLegacyUpdatesOnTheirOwnDay() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let symptom = SymptomDefinition(name: "Synthetic Headache", category: "Physical", isBuiltIn: false, sortOrder: 0)
        let range = StatisticsDateRange(start: sleepDate(8, 0), end: sleepDate(15, 0))
        let legacy = SymptomEpisode(
            symptomDefinitionID: symptom.id, startDate: sleepDate(7, 12), endDate: sleepDate(11, 12)
        )
        let aLegacyChange = SymptomChange(episodeID: legacy.id, timestamp: sleepDate(8, 12), severity: 2)
        let aLegacyInitialRating = SymptomChange(episodeID: legacy.id, timestamp: legacy.startDate, severity: 3)
        let first = SymptomEntryPersistence.create(
            in: context, symptomID: symptom.id, timestamp: sleepDate(10, 9), severity: 3
        )
        let second = SymptomEntryPersistence.create(
            in: context, symptomID: symptom.id, timestamp: sleepDate(10, 19), severity: 1
        )
        let checkIn = DailyCheckIn(entryDate: sleepDate(10, 12))
        let dailyRating = DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: symptom.id, severity: 2)
        let allChanges = try context.fetch(FetchDescriptor<SymptomChange>()) + [aLegacyInitialRating, aLegacyChange]
        let dates = [8, 9, 10, 11].map { sleepDate($0, 0) }

        let result = ComparisonEngine(
            outcome: .symptom(symptom.id), factor: .health(.walkingSpeed), range: range,
            checkIns: [checkIn], observations: [dailyRating], episodes: [first, second, legacy],
            changes: allChanges, events: [], medicationEvents: [],
            healthValues: Dictionary(uniqueKeysWithValues: dates.map { ($0, 2.0) }), calendar: calendar
        )

        XCTAssertEqual(result.outcomeDayCount, 2)
        XCTAssertEqual(result.pairs.map(\.date), [sleepDate(10, 0), sleepDate(8, 0)])
        XCTAssertEqual(result.pairs.map(\.outcome), [3, 2])
        XCTAssertEqual(result.groups.map(\.count), [2])
        XCTAssertEqual(result.groups.map(\.mean), [2.5])
    }

    @MainActor
    func testComparisonKeepsEqualHealthReadingsInTheSameGroup() throws {
        let range = StatisticsDateRange(start: sleepDate(8, 0), end: sleepDate(16, 0))
        let days = (8...11).map { sleepDate($0, 0) }
        let checkIns = days.enumerated().map { index, date in
            let checkIn = DailyCheckIn(entryDate: date)
            checkIn.mood = index + 1
            return checkIn
        }
        let readings = Dictionary(uniqueKeysWithValues: zip(days, [1.0, 2.0, 2.0, 4.0]))
        let result = ComparisonEngine(
            outcome: .mood, factor: .health(.walkingSpeed), range: range, checkIns: checkIns,
            observations: [], episodes: [], changes: [], events: [], medicationEvents: [],
            healthValues: readings, calendar: calendar
        )
        let ties = result.pairs.filter { $0.factorValue == 2 }
        let lower = try XCTUnwrap(result.pairs.first { $0.factorValue == 1 })
        let upper = try XCTUnwrap(result.pairs.first { $0.factorValue == 4 })

        XCTAssertEqual(ties.count, 2)
        XCTAssertEqual(Set(ties.map(\.group)).count, 1)
        XCTAssertNotEqual(lower.group, upper.group)
        XCTAssertEqual(result.groups.reduce(0) { $0 + $1.count }, 4)
    }

    @MainActor
    func testComparisonLifeEventsExcludeHistoricalNotesAndManualAssessments() {
        let range = StatisticsDateRange(start: sleepDate(8, 0), end: sleepDate(13, 0))
        let checkIns = (8...12).map { day in
            let checkIn = DailyCheckIn(entryDate: sleepDate(day, 12))
            checkIn.mood = 3
            return checkIn
        }
        let lifeEvents = [
            JournalEvent(timestamp: range.start, category: JournalEventCategory.positiveEvent.rawValue),
            JournalEvent(timestamp: sleepDate(8, 10), category: JournalEventCategory.stressfulEvent.rawValue),
            JournalEvent(timestamp: sleepDate(9, 12), category: JournalEventCategory.originalHistoricalNote),
            JournalEvent(timestamp: sleepDate(10, 12), category: ManualAssessmentKind.balance.rawValue),
            JournalEvent(timestamp: range.end, category: JournalEventCategory.stressfulEvent.rawValue)
        ]
        let result = ComparisonEngine(
            outcome: .mood, factor: .lifeEvents, range: range, checkIns: checkIns,
            observations: [], episodes: [], changes: [], events: lifeEvents, medicationEvents: [],
            calendar: calendar
        )

        XCTAssertEqual(result.outcomeDayCount, 5)
        XCTAssertEqual(result.pairs.filter { $0.group == 1 }.map(\.date), [range.start])
        XCTAssertEqual(result.groups.map(\.count), [4, 1])
    }

    @MainActor
    func testComparisonMedicationGroupsUseOnlyExplicitStartsStopsAndDoseChanges() {
        let range = StatisticsDateRange(start: sleepDate(8, 0), end: sleepDate(15, 0))
        let medication = Medication(name: "Synthetic Medication")
        let checkIns = (8...14).map { day in
            let checkIn = DailyCheckIn(entryDate: sleepDate(day, 12))
            checkIn.mood = 3
            return checkIn
        }
        let codes = [
            "medicationStarted", "medicationStopped", "doseChanged",
            "missedDose", "lateDose", "prnDose", "suspectedSideEffect", "doseChanged"
        ]
        let medicationEvents = codes.enumerated().map { index, type in
            MedicationEvent(medicationID: medication.id, eventType: type, timestamp: sleepDate(index + 8, 0))
        }

        let result = ComparisonEngine(
            outcome: .mood, factor: .medicationChanges, range: range, checkIns: checkIns,
            observations: [], episodes: [], changes: [], events: [], medicationEvents: medicationEvents,
            calendar: calendar
        )

        XCTAssertEqual(result.pairs.filter { $0.group == 1 }.map(\.date), [sleepDate(10, 0), sleepDate(9, 0), range.start])
        XCTAssertEqual(result.groups.map(\.count), [4, 3])
    }

    @MainActor
    func testComparisonUsesLatestRecordedValueForEachCheckInFieldOnTheDay() throws {
        let range = StatisticsDateRange(start: sleepDate(8, 0), end: sleepDate(9, 0))
        let morning = DailyCheckIn(entryDate: sleepDate(8, 8))
        morning.mood = 1
        morning.mentalEffortTolerance = 0
        let afternoon = DailyCheckIn(entryDate: sleepDate(8, 13))
        afternoon.mood = 4
        let evening = DailyCheckIn(entryDate: sleepDate(8, 22))
        evening.mentalEffortTolerance = nil

        let result = ComparisonEngine(
            outcome: .mood, factor: .mentalEffort, range: range,
            checkIns: [evening, afternoon, morning], observations: [], episodes: [], changes: [],
            events: [], medicationEvents: [], calendar: calendar
        )
        let day = try XCTUnwrap(result.pairs.first)

        XCTAssertEqual(result.pairs.count, 1)
        XCTAssertEqual(day.date, range.start)
        XCTAssertEqual(day.outcome, 4)
        XCTAssertEqual(day.factorValue, 0)
    }

    func testRecoveryPeriodsUseAdjacentCompletedDaysAcrossDaylightSaving() throws {
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))

        for (month, day, expectedHours) in [(3, 11, 167.0), (11, 4, 169.0)] {
            let now = try XCTUnwrap(localCalendar.date(from: DateComponents(
                year: 2026, month: month, day: day, hour: 16
            )))
            let today = localCalendar.startOfDay(for: now)
            let periods = RecoveryPeriods(days: 7, endingBefore: now, calendar: localCalendar)
            let currentStart = try XCTUnwrap(localCalendar.date(byAdding: .day, value: -7, to: today))
            let previousStart = try XCTUnwrap(localCalendar.date(byAdding: .day, value: -14, to: today))

            XCTAssertEqual(periods.days, 7)
            XCTAssertEqual(periods.current, .init(start: currentStart, end: today))
            XCTAssertEqual(periods.previous, .init(start: previousStart, end: currentStart))
            XCTAssertEqual(periods.combined, .init(start: previousStart, end: today))
            XCTAssertEqual(periods.current.end.timeIntervalSince(periods.current.start), expectedHours * 3_600)
            XCTAssertTrue(periods.current.contains(currentStart))
            XCTAssertFalse(periods.previous.contains(currentStart))
            XCTAssertFalse(periods.current.contains(today))
            XCTAssertFalse(periods.combined.contains(now))
        }
    }

    func testRecoveryPeriodsUses365DaysAcrossLeapDay() {
        let periods = RecoveryPeriods(
            days: 365, endingBefore: date(year: 2024, month: 3, day: 1, hour: 12), calendar: calendar
        )

        XCTAssertEqual(periods.current, .init(
            start: date(year: 2023, month: 3, day: 2), end: date(year: 2024, month: 3, day: 1)
        ))
        XCTAssertEqual(periods.previous, .init(
            start: date(year: 2022, month: 3, day: 2), end: periods.current.start
        ))
        XCTAssertTrue(periods.current.contains(date(year: 2024, month: 2, day: 29, hour: 12)))
    }

    func testRecoverySeriesOnlyCalculatesChangeWithBothPeriodsComplete() {
        let periods = RecoveryPeriods(days: 2, endingBefore: sleepDate(16, 12), calendar: calendar)
        let measurements = [
            sleepDate(12, 0): 3.0, sleepDate(13, 0): 1.0, sleepDate(14, 0): 0.0, sleepDate(15, 0): 2.0
        ]
        let complete = RecoverySeries(values: measurements, periods: periods, calendar: calendar)
        XCTAssertEqual(complete.current.map(\.date), [sleepDate(14, 0), sleepDate(15, 0)])
        XCTAssertEqual(complete.current.map(\.value), [0, 2])
        XCTAssertEqual(complete.previous.map(\.date), [sleepDate(12, 0), sleepDate(13, 0)])
        XCTAssertEqual(complete.currentMean, 1)
        XCTAssertEqual(complete.previousMean, 2)
        XCTAssertEqual(complete.change, -1)

        var sparseMeasurements = measurements
        sparseMeasurements[sleepDate(15, 0)] = nil
        sparseMeasurements[periods.current.end] = 9
        sparseMeasurements[sleepDate(11, 0)] = 9
        let sparse = RecoverySeries(values: sparseMeasurements, periods: periods, calendar: calendar)
        XCTAssertEqual(sparse.current.map(\.date), [sleepDate(14, 0)])
        XCTAssertEqual(sparse.currentMean, 0)
        XCTAssertEqual(sparse.previousMean, 2)
        XCTAssertNil(sparse.change)

        let empty = RecoverySeries(values: [:], periods: periods, calendar: calendar)
        XCTAssertTrue(empty.current.isEmpty)
        XCTAssertTrue(empty.previous.isEmpty)
        XCTAssertNil(empty.currentMean)
        XCTAssertNil(empty.previousMean)
        XCTAssertNil(empty.change)
    }

    @MainActor
    func testRecoveryDashboardKeepsSymptomCategoriesAndSeparateDailyPeakRatings() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let periods = RecoveryPeriods(days: 3, endingBefore: sleepDate(16, 12), calendar: calendar)
        let cognitive = SymptomDefinition(
            name: "Synthetic Symptom", category: "Cognitive", isBuiltIn: false, sortOrder: 0
        )
        let neurological = SymptomDefinition(
            name: "Synthetic Symptom", category: "Neurological / Sensory", isBuiltIn: false, sortOrder: 1, isActive: false
        )
        let unrated = SymptomDefinition(name: "Unrated", category: "Custom", isBuiltIn: false, sortOrder: 2)
        let archivedID = UUID()
        let legacy = SymptomEpisode(
            symptomDefinitionID: cognitive.id, startDate: sleepDate(8, 12), endDate: sleepDate(14, 12)
        )
        let unratedEpisode = SymptomEpisode(symptomDefinitionID: unrated.id, startDate: sleepDate(13, 10))
        let morning = SymptomEntryPersistence.create(
            in: context, symptomID: cognitive.id, timestamp: sleepDate(14, 8), severity: 3
        )
        let evening = SymptomEntryPersistence.create(
            in: context, symptomID: cognitive.id, timestamp: sleepDate(14, 21), severity: 1
        )
        let checkIn = DailyCheckIn(entryDate: sleepDate(14, 12))
        let zeroCheckIn = DailyCheckIn(entryDate: sleepDate(11, 12))
        let observations = [
            DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: cognitive.id, severity: 2),
            DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: neurological.id, severity: 1),
            DailySymptomObservation(checkInID: zeroCheckIn.id, symptomDefinitionID: cognitive.id, severity: 0),
            DailySymptomObservation(checkInID: zeroCheckIn.id, symptomDefinitionID: archivedID, severity: 3)
        ]
        let changes = try context.fetch(FetchDescriptor<SymptomChange>()) + [
            SymptomChange(episodeID: legacy.id, timestamp: legacy.startDate, severity: 3),
            SymptomChange(episodeID: legacy.id, timestamp: sleepDate(12, 9), severity: 2),
            SymptomChange(episodeID: legacy.id, timestamp: sleepDate(16, 0), severity: 3)
        ]
        let dashboard = RecoveryDashboard(
            periods: periods, definitions: [cognitive, neurological, unrated], checkIns: [checkIn, zeroCheckIn],
            observations: observations, episodes: [legacy, morning, evening, unratedEpisode], changes: changes,
            medicationEvents: [], calendar: calendar
        )

        XCTAssertEqual(Set(dashboard.symptoms.map(\.id)), Set([cognitive.id, neurological.id, archivedID]))
        let cognition = try XCTUnwrap(dashboard.symptoms.first { $0.id == cognitive.id })
        XCTAssertEqual(cognition.category, "Cognitive")
        XCTAssertEqual(cognition.series.current.map(\.date), [sleepDate(14, 0)])
        XCTAssertEqual(cognition.series.current.map(\.value), [3])
        XCTAssertEqual(cognition.series.previous.map(\.date), [sleepDate(11, 0), sleepDate(12, 0)])
        XCTAssertEqual(cognition.series.previous.map(\.value), [0, 2])
        XCTAssertNil(cognition.series.change)
        let neurology = try XCTUnwrap(dashboard.symptoms.first { $0.id == neurological.id })
        XCTAssertEqual(neurology.name, cognition.name)
        XCTAssertEqual(neurology.category, "Neurological / Sensory")
        XCTAssertEqual(neurology.series.current.map(\.value), [1])
        let archived = try XCTUnwrap(dashboard.symptoms.first { $0.id == archivedID })
        XCTAssertEqual(archived.name, "Archived Symptom")
        XCTAssertEqual(archived.category, "Other")
        XCTAssertEqual(archived.series.previous.map(\.value), [3])
    }

    @MainActor
    func testRecoveryDashboardSummarizesEachRecordedCheckInMeasureIndependently() {
        let periods = RecoveryPeriods(days: 3, endingBefore: sleepDate(16, 12), calendar: calendar)
        let morning = DailyCheckIn(entryDate: sleepDate(13, 8))
        morning.mood = 1
        morning.mentalEffortTolerance = 0
        morning.functionalImpact = 3
        morning.anxiety = 0
        let evening = DailyCheckIn(entryDate: sleepDate(13, 20))
        evening.mood = 4
        evening.energy = 5
        let missing = DailyCheckIn(entryDate: sleepDate(14, 12))
        let older = DailyCheckIn(entryDate: sleepDate(11, 12))
        older.anxiety = 2
        let today = DailyCheckIn(entryDate: periods.current.end)
        today.functionalImpact = 4

        let dashboard = RecoveryDashboard(
            periods: periods, definitions: [], checkIns: [evening, today, missing, morning, older],
            observations: [], episodes: [], changes: [], medicationEvents: [], calendar: calendar
        )

        for series in [dashboard.mood, dashboard.mentalEffort, dashboard.functionalImpact, dashboard.anxiety, dashboard.energy] {
            XCTAssertEqual(series.current.map(\.date), [sleepDate(13, 0)])
            XCTAssertNil(series.change)
        }
        XCTAssertEqual(dashboard.mood.currentMean, 4)
        XCTAssertEqual(dashboard.mentalEffort.currentMean, 0)
        XCTAssertEqual(dashboard.functionalImpact.currentMean, 3)
        XCTAssertEqual(dashboard.anxiety.currentMean, 0)
        XCTAssertEqual(dashboard.anxiety.previousMean, 2)
        XCTAssertEqual(dashboard.energy.currentMean, 5)
        XCTAssertNil(dashboard.energy.previousMean)
    }

    @MainActor
    func testRecoveryDashboardKeepsOnlyExplicitMedicationChangesInBothPeriods() {
        let periods = RecoveryPeriods(days: 3, endingBefore: sleepDate(16, 12), calendar: calendar)
        let medication = Medication(name: "Synthetic Medication")
        let started = MedicationEvent(
            medicationID: medication.id, eventType: "medicationStarted", timestamp: periods.previous.start
        )
        let changed = MedicationEvent(
            medicationID: medication.id, eventType: "doseChanged", timestamp: periods.current.start
        )
        let stopped = MedicationEvent(
            medicationID: medication.id, eventType: "medicationStopped", timestamp: sleepDate(15, 12)
        )
        let noise = ["missedDose", "lateDose", "prnDose", "suspectedSideEffect"].map {
            MedicationEvent(medicationID: medication.id, eventType: $0, timestamp: sleepDate(14, 12))
        } + [
            MedicationEvent(medicationID: medication.id, eventType: "medicationStarted", timestamp: sleepDate(9, 12)),
            MedicationEvent(medicationID: medication.id, eventType: "doseChanged", timestamp: periods.current.end)
        ]
        let dashboard = RecoveryDashboard(
            periods: periods, definitions: [], checkIns: [], observations: [], episodes: [], changes: [],
            medicationEvents: [changed, started, stopped] + noise, calendar: calendar
        )

        XCTAssertEqual(dashboard.medicationChanges.map(\.id), [stopped.id, changed.id, started.id])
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
    func testManualAssessmentLifecycleAndIsolation() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let when = date(year: 2026, month: 9, day: 1)
        let now = date(year: 2026, month: 9, day: 8)
        let lifeEvent = JournalEvent(timestamp: now, category: "medical", notes: "Appointment")
        context.insert(lifeEvent)
        try context.save()
        let id = try ManualAssessmentPersistence.save(
            in: container.mainContext, kind: .balance, timestamp: when, result: "  12 seconds  ", now: now
        )
        let records = try context.fetch(FetchDescriptor<JournalEvent>())
        let assessment = try XCTUnwrap(records.first { $0.id == id })
        XCTAssertEqual(assessment.notes, "12 seconds")
        XCTAssertFalse(assessment.patientMarkedForReport)
        XCTAssertNil(assessment.impact)
        XCTAssertEqual(ReportSourceData(journalEvents: records).events.map(\.id), [lifeEvent.id])
        for lifeOnly in [true, false] {
            let range = StatisticsDateRange.allHistory(
                journalEvents: records, lifeEventsOnly: lifeOnly, endingOn: now, calendar: calendar
            )
            XCTAssertEqual(range.start, calendar.startOfDay(for: now))
        }
        XCTAssertThrowsError(try ManualAssessmentPersistence.save(
            in: container.mainContext, eventID: lifeEvent.id, kind: .strength, timestamp: when, result: "5 reps", now: now
        ))
        XCTAssertThrowsError(try ManualAssessmentPersistence.delete(in: container.mainContext, eventID: lifeEvent.id))
        XCTAssertThrowsError(try ManualAssessmentPersistence.save(
            in: container.mainContext, kind: .other, timestamp: when, result: "  ", now: now
        ))
        XCTAssertThrowsError(try ManualAssessmentPersistence.save(
            in: container.mainContext, kind: .other, timestamp: now.addingTimeInterval(1), result: "Test", now: now
        ))
        let edited = try ManualAssessmentPersistence.save(
            in: container.mainContext, eventID: id, kind: .strength, timestamp: now, result: "5 reps", now: now
        )
        XCTAssertEqual(id, edited)
        let updated = try BackupService.capture(from: context)
        XCTAssertEqual(updated.journalEvents.first { $0.id == id }?.notes, "5 reps")
        XCTAssertEqual(updated.journalEvents.first { $0.id == id }?.category, ManualAssessmentKind.strength.rawValue)
        try ManualAssessmentPersistence.delete(in: container.mainContext, eventID: id)
        XCTAssertEqual(try BackupService.capture(from: context).journalEvents.map(\.id), [lifeEvent.id])
    }

    @MainActor
    func testBackupValidationRejectsInvalidAssessmentFields() throws {
        let container = try integrityTestContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let assessment = JournalEvent(timestamp: .now, category: ManualAssessmentKind.balance.rawValue, notes: "  ")
        context.insert(assessment)
        XCTAssertThrowsError(try BackupService.capture(from: context))
        assessment.notes = "20 seconds"
        assessment.impact = 1
        XCTAssertThrowsError(try BackupService.capture(from: context))
        assessment.impact = nil
        assessment.patientMarkedForReport = true
        XCTAssertThrowsError(try BackupService.capture(from: context))
        assessment.patientMarkedForReport = false
        XCTAssertNoThrow(try BackupService.capture(from: context))
    }

    @MainActor
    func testManualAssessmentBackupRestoreAndPortableExport() throws {
        let container = try integrityTestContainer()
        let when = date(year: 2026, month: 9, day: 1)
        let id = try ManualAssessmentPersistence.save(
            in: container.mainContext, kind: .balance, timestamp: when, result: "Balance, 20 seconds", now: when
        )
        let snapshot = try BackupService.capture(from: container.mainContext)
        XCTAssertEqual(snapshot.metadata.schemaVersion, 2)
        XCTAssertEqual(HealthJournalBackup.requiredVersion(for: []), 1)
        let encrypted = try BackupService.encryptedData(for: snapshot, password: "Synthetic-test-passphrase")
        let restored = try BackupService.decryptAndValidate(encrypted, password: "Synthetic-test-passphrase")
        let destination = try integrityTestContainer()
        try BackupService.restore(restored, into: destination.mainContext)
        let record = try XCTUnwrap(destination.mainContext.fetch(FetchDescriptor<JournalEvent>()).first)
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(record.timestamp, when)
        XCTAssertEqual(record.category, ManualAssessmentKind.balance.rawValue)
        XCTAssertEqual(record.notes, "Balance, 20 seconds")
        let files = try PortableExportService.makeFiles(from: snapshot)
        func contents(_ path: String) throws -> String {
            String(decoding: try XCTUnwrap(files.first { $0.path == path }).data, as: UTF8.self)
        }
        XCTAssertTrue(try contents("data/manual-assessments.csv").contains("Balance, 20 seconds"))
        XCTAssertFalse(try contents("data/life-events.csv").contains("Balance, 20 seconds"))
        XCTAssertTrue(try contents("json/complete-export.json").contains("Balance, 20 seconds"))
        let archive = try PortableExportService.createArchive(from: snapshot)
        defer { archive.remove() }
        let portable = try PortableExportService.validatedSnapshot(from: Data(contentsOf: archive.url))
        XCTAssertEqual(portable.metadata.schemaVersion, 2)
        XCTAssertEqual(portable.journalEvents.first?.id, id)
        XCTAssertEqual(portable.journalEvents.first?.notes, "Balance, 20 seconds")
    }

    func testAppointmentRangeIncludesTheVisitAndCurrentCalendarDays() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        func march(_ day: Int, _ hour: Int) throws -> Date {
            try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour)))
        }
        let visit = try march(7, 14)
        let today = try march(9, 11)
        let range = AppointmentSummary.range(since: visit, today: today, calendar: local)

        XCTAssertEqual(range.start, try march(7, 0))
        XCTAssertEqual(range.end, try march(10, 0))
        XCTAssertTrue(range.contains(try march(7, 0)))
        XCTAssertTrue(range.contains(try march(9, 23)))
        XCTAssertFalse(range.contains(try march(10, 0)))
        XCTAssertEqual(range.end.timeIntervalSince(range.start), 71 * 3600)
        let todayOnly = AppointmentSummary.range(since: today, today: today, calendar: local)
        XCTAssertEqual(todayOnly.start, try march(9, 0))
        XCTAssertEqual(todayOnly.end, try march(10, 0))
    }

    @MainActor
    func testAppointmentSummaryComparesRecordedSymptomsAndFunctionWithoutPrivateCheckInNotes() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let range = AppointmentSummary.range(since: sleepDate(10, 12), today: sleepDate(12, 12), calendar: calendar)
        let returning = SymptomDefinition(name: "Synthetic headache", category: "General Physical", isBuiltIn: false, sortOrder: 0)
        let first = SymptomDefinition(name: "Synthetic dizziness", category: "Neurological / Sensory", isBuiltIn: false, sortOrder: 1)
        let checkIns = (7...12).map { day in
            let checkIn = DailyCheckIn(entryDate: sleepDate(day, 12), notes: "Private check-in detail")
            checkIn.functionalImpact = day < 10 ? 1 : 3
            return checkIn
        }
        let observations = checkIns.enumerated().map { index, checkIn in
            DailySymptomObservation(checkInID: checkIn.id, symptomDefinitionID: returning.id, severity: index < 3 ? 1 : 2)
        } + [
            DailySymptomObservation(checkInID: checkIns[0].id, symptomDefinitionID: first.id, severity: 0),
            DailySymptomObservation(checkInID: checkIns[4].id, symptomDefinitionID: first.id, severity: 3)
        ]
        let laterLog = SymptomEntryPersistence.create(
            in: context, symptomID: returning.id, timestamp: sleepDate(11, 21), severity: 2
        )
        let changes = try context.fetch(FetchDescriptor<SymptomChange>())
        let summary = AppointmentSummary(
            range: range, definitions: [returning, first], checkIns: checkIns, observations: observations,
            episodes: [laterLog], changes: changes, medications: [], medicationEvents: [], events: [],
            health: nil, calendar: calendar
        )
        let returningItem = try XCTUnwrap(summary.items.first { $0.id == "symptom-\(returning.id)" })
        let firstItem = try XCTUnwrap(summary.items.first { $0.id == "symptom-\(first.id)" })
        let function = try XCTUnwrap(summary.items.first { $0.id == "function-impact" })
        XCTAssertEqual(summary.range, range)
        XCTAssertTrue(returningItem.detail?.contains("Since visit") == true)
        XCTAssertTrue(returningItem.detail?.contains("Before visit") == true)
        XCTAssertTrue(returningItem.detail?.contains("Change") == true)
        XCTAssertFalse(returningItem.detail?.contains("First positive rating") == true)
        XCTAssertTrue(firstItem.detail?.contains("First positive rating") == true)
        XCTAssertFalse(firstItem.detail?.contains("Change") == true)
        XCTAssertTrue(function.detail?.contains("Change") == true)
        XCTAssertFalse(summary.items.contains { $0.detail?.contains("Private check-in detail") == true })
    }

    @MainActor
    func testAppointmentCandidatesAndProtectedPDFShareTheExactSelection() throws {
        let range = AppointmentSummary.range(since: sleepDate(10, 12), today: sleepDate(12, 12), calendar: calendar)
        let med = Medication(name: "Synthetic Medication")
        let doseChange = MedicationEvent(
            medicationID: med.id, eventType: "doseChanged", timestamp: range.start, notes: "Dose change detail"
        )
        let missed = MedicationEvent(
            medicationID: med.id, eventType: "missedDose", timestamp: range.start, notes: "Missed dose detail"
        )
        let regimen = MedicationDosePeriod(
            medicationID: med.id, doseText: "10 mg", frequencyText: "Daily", startDate: sleepDate(9, 0),
            endDate: sleepDate(12, 23)
        )
        let family = JournalEvent(
            timestamp: sleepDate(12, 23), category: JournalEventCategory.family.rawValue, notes: "Selected family detail"
        )
        let original = JournalEvent(
            timestamp: range.start, category: JournalEventCategory.originalHistoricalNote, notes: "Private original note"
        )
        let assessment = JournalEvent(
            timestamp: range.start, category: ManualAssessmentKind.balance.rawValue, notes: "Private assessment"
        )
        let question = JournalEvent(
            timestamp: sleepDate(7, 12), category: AppointmentQuestion.category, notes: "Should I bring my tracker?"
        )
        let outOfRange = JournalEvent(
            timestamp: range.end, category: JournalEventCategory.family.rawValue, notes: "Out of range"
        )
        let metrics = [
            HealthMetricSummary(id: "sleep", section: "Sleep", label: "Average sleep", value: "7 hr"),
            HealthMetricSummary(id: "steps", section: "Activity", label: "Steps", value: nil)
        ]
        func assemble(health: HealthKitSnapshot?) -> AppointmentSummary {
            AppointmentSummary(
                range: range, definitions: [], checkIns: [], observations: [], episodes: [], changes: [],
                medications: [med], medicationEvents: [doseChange, missed], dosePeriods: [regimen],
                events: [family, original, assessment, question, outOfRange], health: health, calendar: calendar
            )
        }
        let summary = assemble(health: HealthKitSnapshot(startDate: range.start, endDate: range.end, metrics: metrics))
        let questionID = "question-\(question.id)"
        let familyID = "event-\(family.id)"
        let allIDs = Set(summary.items.map(\.id))
        XCTAssertEqual(allIDs, [
            questionID, familyID, "medication-\(doseChange.id)", "dose-end-\(regimen.id)", "health-sleep"
        ])
        XCTAssertEqual(summary.items.first { $0.id == questionID }?.title, "Should I bring my tracker?")
        XCTAssertTrue(summary.items.first { $0.id == familyID }?.detail?.contains("Selected family detail") == true)
        let wrongRange = assemble(health: HealthKitSnapshot(
            startDate: sleepDate(9, 0), endDate: range.end, metrics: metrics
        ))
        XCTAssertFalse(wrongRange.items.contains { $0.category == .health })

        let chosen: Set<String> = [questionID, familyID]
        let preview = summary.items.filter { chosen.contains($0.id) }
        let document = summary.document(selecting: chosen.union(["unknown-item"]))
        XCTAssertEqual(document.title, "Appointment Preparation")
        let dateStyle = Date.FormatStyle(
            date: .abbreviated, time: .omitted, calendar: calendar, timeZone: calendar.timeZone
        )
        XCTAssertEqual(document.dateRange,
                       "\(range.start.formatted(dateStyle)) – \(sleepDate(12, 23).formatted(dateStyle))")
        XCTAssertEqual(document.sections.map(\.title), preview.map { $0.category.title })
        XCTAssertEqual(document.sections.flatMap(\.items).map(\.title), preview.map(\.title))
        XCTAssertEqual(document.sections.flatMap(\.items).map(\.detail), preview.map(\.detail))
        XCTAssertTrue(summary.document(selecting: []).sections.isEmpty)

        let export = try ReportPDFExporter.generate(document)
        defer { export.remove() }
        let attributes = try FileManager.default.attributesOfItem(atPath: export.url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let directory = export.url.deletingLastPathComponent()
        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        XCTAssertEqual(directoryAttributes[.posixPermissions] as? Int, 0o700)
        // The simulator can omit the iOS data-protection class. Require it on devices.
        #if targetEnvironment(simulator)
        if attributes[.protectionKey] != nil {
            XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
        }
        #else
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
        #endif
        let pdf = try XCTUnwrap(PDFDocument(url: export.url))
        let content = try XCTUnwrap(pdf.string)
        XCTAssertTrue(content.contains("Should I bring my tracker?"))
        XCTAssertTrue(content.contains("Selected family detail"))
        for excluded in ["Dose change detail", "Average sleep", "Private original note", "Private assessment"] {
            XCTAssertFalse(content.contains(excluded))
        }
        export.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: export.url.path))
    }

    func testAppointmentSelectionsSurviveOnlyTransientHealthRefresh() {
        let metric = AppointmentSummary.Item(id: "health-sleep", category: .health, title: "Sleep", detail: "7 hr")
        let loading = AppointmentAvailability(items: [], loadingHealth: true)
        let kept = loading.retaining([metric.id, "question-deleted"])
        XCTAssertEqual(kept, [metric.id])
        XCTAssertTrue(loading.ids.intersection(kept).isEmpty)
        XCTAssertEqual(AppointmentAvailability(items: [metric], loadingHealth: false).retaining(kept), kept)
        XCTAssertTrue(AppointmentAvailability(items: [], loadingHealth: false).retaining(kept).isEmpty)
    }

    @MainActor
    func testAppointmentQuestionLifecycleLeavesLifeEventsUntouched() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let savedAt = sleepDate(8, 12)
        let editedAt = sleepDate(12, 12)
        let lifeEvent = JournalEvent(
            timestamp: sleepDate(15, 12), category: JournalEventCategory.family.rawValue, notes: "Family event"
        )
        context.insert(lifeEvent)
        try context.save()

        XCTAssertThrowsError(try AppointmentQuestion.save(in: context, text: "   \n ", now: savedAt))
        let id = try AppointmentQuestion.save(in: context, text: "  Should I bring my tracker?  ", now: savedAt)
        let created = try XCTUnwrap(try context.fetch(FetchDescriptor<JournalEvent>()).first { $0.id == id })
        XCTAssertTrue(AppointmentQuestion.matches(created.category))
        XCTAssertEqual(created.notes, "Should I bring my tracker?")
        XCTAssertEqual(created.timestamp, savedAt)
        XCTAssertEqual(created.createdAt, savedAt)
        XCTAssertEqual(created.modifiedAt, savedAt)
        XCTAssertNil(created.impact)
        XCTAssertFalse(created.patientMarkedForReport)

        XCTAssertThrowsError(try AppointmentQuestion.save(
            in: context, eventID: lifeEvent.id, text: "Overwrite family event", now: editedAt
        ))
        XCTAssertThrowsError(try AppointmentQuestion.delete(in: context, eventID: lifeEvent.id))
        XCTAssertThrowsError(try AppointmentQuestion.delete(in: context, eventID: UUID()))
        XCTAssertEqual(try AppointmentQuestion.save(
            in: context, eventID: id, text: "Should I bring the printed chart?", now: editedAt
        ), id)
        let edited = try XCTUnwrap(try context.fetch(FetchDescriptor<JournalEvent>()).first { $0.id == id })
        XCTAssertEqual(edited.notes, "Should I bring the printed chart?")
        XCTAssertEqual(edited.timestamp, savedAt)
        XCTAssertEqual(edited.createdAt, savedAt)
        XCTAssertEqual(edited.modifiedAt, editedAt)

        let events = try context.fetch(FetchDescriptor<JournalEvent>())
        XCTAssertEqual(ReportSourceData(journalEvents: events).events.map(\.id), [lifeEvent.id])
        for lifeEventsOnly in [true, false] {
            let range = StatisticsDateRange.allHistory(
                journalEvents: events, lifeEventsOnly: lifeEventsOnly, endingOn: lifeEvent.timestamp, calendar: calendar
            )
            XCTAssertEqual(range.start, sleepDate(15, 0))
        }
        try AppointmentQuestion.delete(in: context, eventID: id)
        let remaining = try context.fetch(FetchDescriptor<JournalEvent>())
        XCTAssertEqual(remaining.map(\.id), [lifeEvent.id])
        XCTAssertEqual(remaining.first?.notes, "Family event")
    }

    @MainActor
    func testAppointmentQuestionsRoundTripThroughBackupAndPortableExport() throws {
        let container = try integrityTestContainer()
        let context = container.mainContext
        let savedAt = sleepDate(8, 12)
        let question = "Should I bring the chart, and the tracker?"
        let id = try AppointmentQuestion.save(in: context, text: question, now: savedAt)
        try ManualAssessmentPersistence.save(
            in: context, kind: .balance, timestamp: savedAt, result: "Synthetic balance result", now: savedAt
        )

        let snapshot = try BackupService.capture(from: context)
        XCTAssertEqual(snapshot.metadata.schemaVersion, 3)
        let encrypted = try BackupService.encryptedData(for: snapshot, password: "Synthetic-test-passphrase")
        let restored = try BackupService.decryptAndValidate(encrypted, password: "Synthetic-test-passphrase")
        let destination = try integrityTestContainer()
        try BackupService.restore(restored, into: destination.mainContext)
        let records = try destination.mainContext.fetch(FetchDescriptor<JournalEvent>())
        let restoredQuestion = try XCTUnwrap(records.first { $0.id == id })
        XCTAssertTrue(AppointmentQuestion.matches(restoredQuestion.category))
        XCTAssertEqual(restoredQuestion.timestamp, savedAt)
        XCTAssertEqual(restoredQuestion.notes, question)
        XCTAssertTrue(records.contains { ManualAssessmentKind.matches($0.category) })

        let files = try PortableExportService.makeFiles(from: snapshot)
        func contents(_ path: String) throws -> String {
            String(decoding: try XCTUnwrap(files.first { $0.path == path }).data, as: UTF8.self)
        }
        XCTAssertTrue(try contents("data/appointment-questions.csv").contains(question))
        XCTAssertFalse(try contents("data/life-events.csv").contains(question))
        XCTAssertFalse(try contents("data/manual-assessments.csv").contains(question))
        let archive = try PortableExportService.createArchive(from: snapshot)
        defer { archive.remove() }
        let portable = try PortableExportService.validatedSnapshot(from: Data(contentsOf: archive.url))
        XCTAssertEqual(portable.metadata.schemaVersion, 3)
        XCTAssertEqual(portable.journalEvents.first { $0.id == id }?.notes, question)

        try AppointmentQuestion.delete(in: context, eventID: id)
        let assessmentOnly = try BackupService.capture(from: context)
        XCTAssertEqual(assessmentOnly.metadata.schemaVersion, 2)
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
