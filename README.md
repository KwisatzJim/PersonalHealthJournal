# Personal Health Journal

## Why this exists
I had another concussion recently and have been having memory problems (in addition to other symptoms) that made it difficult to remember everything I should tell my doctors, Existing methods I was using like Notes weren't working very well in my condition. So I created this to provide everything I need in an easy to log fashion.

## About the app

Personal Health Journal is a local-first iPhone app for recording daily health information, symptoms, medications, notable events, and Apple Health summaries. It provides trends, clinician-oriented reports, encrypted backups, portable exports, and privacy-reviewed AI-assisted analysis.

The journal database remains the authoritative source. AI features analyze only information assembled from the database and authorized Apple Health data; they do not replace or modify those records.

## Logging symptoms

Choose **Log a Symptom**, select a symptom and severity, then tap **Save**. Each save records the current date and time. You can log the same symptom again at any time, even if an older entry never had an end date. To record a past symptom, use **Historical Entry**. To correct a time, severity, or note, use **History**.

Trends shows individual ratings. Older entries retain their recorded updates and end dates. You can back up repeated entries and restore them with this version. Older versions may reject those backups because they checked for overlapping episodes.

## Report periods

Choose **All** to cover the earliest journal entry through today. The Symptom and Life Events reports start with the first entry of their respective kind. With no entries, the range defaults to today. The usual summary and excerpt limits still apply to Psychiatry, Primary Care, and Complete reports.

## Symptom Report

Open **Reports → Symptom Report** and choose Last 30 Days, Last 90 Days, All, or Custom. Each log shows the symptom name, date, time, severity, and any notes. Repeated logs and older updates appear separately, oldest first.

Daily Check-In ratings above zero show the check-in date because they have no symptom time. General check-in notes stay private. Review the preview before tapping **Generate PDF**. The PDF includes every listed entry and its full symptom notes, even when **Include in Next Report** was off.

## Life Events Report

Open **Reports → Life Events Report** and choose the last 30 days, the last 90 days, All, or a custom range. Both dates are included. The report lists events from oldest to newest with the date, time, category, impact when recorded, and full notes.

Review the preview before tapping **Generate PDF**. The PDF includes every listed event, even if you left **Include in Next Report** off. Medication events and entries categorized as original historical notes are excluded. The report runs locally without Apple Health or AI.

## Screenshots

| Home | Daily Check-In |
| --- | --- |
| <img src="docs/screenshots/home.jpg" alt="Personal Health Journal home screen" width="280"> | <img src="docs/screenshots/daily-check-in.jpg" alt="Daily Check-In screen" width="280"> |

| Symptom Catalog | Event Log |
| --- | --- |
| <img src="docs/screenshots/symptom-catalog.jpg" alt="Symptom catalog screen" width="280"> | <img src="docs/screenshots/event-log.jpg" alt="Event logging screen" width="280"> |

| Historical Entry | History |
| --- | --- |
| <img src="docs/screenshots/historical-entry.jpg" alt="Historical entry screen" width="280"> | <img src="docs/screenshots/history.jpg" alt="Journal history screen" width="280"> |

| Trends | Reports |
| --- | --- |
| <img src="docs/screenshots/trends.jpg" alt="Health trends screen" width="280"> | <img src="docs/screenshots/reports.jpg" alt="Available reports screen" width="280"> |

| Health Settings | Privacy and Backup Settings |
| --- | --- |
| <img src="docs/screenshots/settings-health.jpg" alt="Apple Health and journal settings" width="280"> | <img src="docs/screenshots/settings-privacy.jpg" alt="Backup, export, data removal, and privacy lock settings" width="280"> |

## Current development status

Implementation is complete through Phase 51.

Completed Phase 51 — Migration and Regression Review:

- Confirmed Phases 47–50 require no SwiftData schema change or destructive migration.
- Verified migration from the original V1 store and reopening a populated current V7 store without losing record or relationship identifiers.
- Journal creation, editing, and deletion share a tested persistence path; deleting an event preserves unrelated symptom data.
- Revalidated HealthKit permissions, mappings, reports, AI boundaries, and the built app's HealthKit capability and privacy descriptions.
- Corrected HealthKit percentage display for Blood Oxygen, Walking Asymmetry, and Double Support Time; physical-device testing confirmed the values.
- Revalidated AI Analysis, Ask About My Data, exact-date evidence filtering, structured presentation, secure backup behavior, Bitwarden AutoFill, offline operation, and Apple Intelligence-unavailable fallback.
- Confirmed Xcode 27 SDK compatibility and a successful cold launch on an iOS 27 iPhone 18 Pro Simulator.
- Physical-device testing on iOS 27 confirmed On-device Apple Intelligence produces an accurate, readable analysis.
- Final iOS 27 regression suite: 78 tests, 0 failures.

Completed Phase 50 — AI Routing, Privacy, and Failure Testing:

- Provider-failure coverage includes PCC usage-limit fallback and ChatGPT request failure, with regression assertions that reviewed journal and Apple Health-derived payloads remain unchanged.
- AI payload tests cover partially granted and denied HealthKit permission, ensuring only authorized summaries are used while local journal analysis continues.
- HealthKit percentage values are converted from Apple's fractional representation before display, so a Blood Oxygen value of `0.95` appears as `95.0%`; the same conversion protects Walking Asymmetry and Double Support Time. Physical-device testing with real Apple Health data confirmed that all percentage measurements now display correctly.
- Provider isolation tests reject adapters assigned to the wrong tier and responses carrying the wrong request identity or provider tier.
- Large-history testing verifies that local retrieval reduces 1,000 journal records to a maximum of six relevant excerpts before routing and excludes all unrelated entries from the request.
- Exact-date assertions respect the user's localized date format.
- The complete suite passed on an iOS 26.5 iPhone 17 Pro simulator: 73 tests, 0 failures.

Completed Phase 47 — AI Architecture Refactor:

- Central model-routing service with local, on-device Apple, Apple Private Cloud Compute, and ChatGPT tiers.
- On-device Apple Foundation Models support on eligible iOS 26 devices.
- Local semantic retrieval for relevant journal excerpts.
- Structured, readable AI Analysis and Ask About My Data results.
- Collapsible exact request payload in the mandatory privacy preview.
- Runtime network and Apple Intelligence availability checks with readable fallback reasons.
- Provider-specific adapter boundaries and separate consent requirements for ChatGPT.
- Planned provider and routing reason shown before approval.
- Approval pinned to the reviewed provider; changed availability requires another review.
- Privacy-safe routing diagnostics log only the selected tier and operation type.
- Private Cloud Compute limits or temporary failures fall back locally without contacting ChatGPT.
- Routing considers both record count and estimated payload size, preserving room in the on-device model's context window.
- Provider responses are checked for the reviewed request, expected tier, and usable content before display.
- Offline requests stay local and explain when connectivity prevents Private Cloud Compute use.
- Exact-date questions with no retrieved evidence say so directly and do not display unrelated aggregates as matching events.
- Exact-date questions about named catalog symptoms require positive text evidence or a structured symptom record above severity zero.
- Settings includes an AI Provider Availability screen with tier, eligibility, configuration, and network status.
- Analyze My Data and Ask About My Data share an Automatic or Local Only processing preference, enforced during both review and execution.
- Automatic routing distinguishes focused requests from multi-step correlation analysis, preferring PCC for the latter only when PCC is available.

Completed Phase 48 — AI Analysis Readability Redesign:

- Analysis and question responses use structured Summary, Key Findings, Possible Patterns, Data Used, and Limitations sections when applicable.
- Supporting details use progressive disclosure so the most important information remains easy to scan.
- Exact-date answers place relevant dates in the summary and omit unrelated records from Key Findings.
- Questions, observed records, model interpretation, provider information, and medical limitations are visually separated.
- The privacy preview's Exact Request Payload is readable, selectable, and collapsed by default.

Completed Phase 49 — Password Manager AutoFill:

- The credential-like field is the temporary backup-encryption password under Settings → Back Up and Restore; this checkout has no ChatGPT API-key field.
- It remains a native SwiftUI `SecureField` identified to iOS as an existing password using `.textContentType(.password)`.
- Standard system input remains enabled, with capitalization and autocorrection disabled so they cannot alter a password.
- The password remains only in temporary view state and is not saved by the app; Phase 49 does not weaken or replace the existing backup security design.
- Device acceptance testing with Bitwarden confirmed that the iOS “AutoFill Password” route fills the backup password directly without Copy → Paste.

Private Cloud Compute is not enabled. Xcode 27 includes `PrivateCloudComputeLanguageModel`, but PHJ does not yet have a production PCC adapter or Apple's required managed entitlement. Requesting that entitlement requires the Account Holder of a paid Apple Developer Program membership; a free Personal Team account is not sufficient under the current process. ChatGPT is not enabled in this checkout. A production ChatGPT integration must use a secure server boundary and must never embed a normal OpenAI API key in the iPhone app.

## Privacy and AI behavior

Temporary portable ZIPs and report PDFs use iOS Complete File Protection. The app removes its sharing copy after the share sheet finishes or is dismissed. Startup and Delete All App Data clear abandoned temporary copies. Keep files you saved or shared, including encrypted backups, according to the privacy needs of their contents.

- Core journaling works without an AI provider or network connection.
- Automatic routing never escalates a failed Apple/local request to ChatGPT.
- Every AI request has a review screen showing included and excluded information.
- Journal text is included only when local retrieval identifies relevant excerpts for the question.
- Raw Apple Health measurements and unselected journal records are excluded from AI requests.
- ChatGPT requires a separate provider-specific review and explicit approval.
- AI output is informational and is not a diagnosis or a substitute for medical care.
- Diagnostic logs exclude questions, journal text, health values, payloads, and AI responses.

## Project structure

- `PersonalHealthJournal/` — SwiftUI application, SwiftData models, services, reports, backup, and export code.
- `PersonalHealthJournalTests/` — XCTest regression coverage.
- `Personal Health Journal — Codex Implementation Plan.md` — original phased implementation plan.
- `Personal Health Journal — Implementation Plan Update After Phase 46.md` — current plan for Phases 47–51.
- `Personal Health Journal — Product Specification - Codex Blueprint.md` — product specification.

## Requirements

- macOS with Xcode 27 or later for the current development environment. The app itself continues to target iOS 17 or later.
- iOS 17 or later deployment target.
- An iPhone or installed iOS Simulator runtime for running tests.
- Eligible iOS 26 or later hardware with Apple Intelligence enabled for on-device Foundation Models. Because Apple updates the underlying model with operating-system releases, recheck representative prompts after major iOS updates.

No third-party package dependency or cloud account is currently required.

## Build and test

Open `PersonalHealthJournal.xcodeproj` in Xcode and select the `PersonalHealthJournal` scheme.

The current command-line compile check for the app and test target is:

```sh
xcodebuild -project PersonalHealthJournal.xcodeproj \
  -scheme PersonalHealthJournal \
  -destination 'generic/platform=iOS' \
  -configuration Debug \
  -derivedDataPath /tmp/PersonalHealthJournalTestsDerivedData \
  CODE_SIGNING_ALLOWED=NO \
  EXCLUDED_SOURCE_FILE_NAMES=Assets.xcassets \
  build-for-testing
```

Run the XCTest suite on an installed simulator or connected device. If parallel simulator clones fail with `launchSession should not be nil`, retry with `-parallel-testing-enabled NO` before treating it as an application failure.

## Development approach

Changes are implemented as small, testable milestones. Preserve existing stored data and working behavior, keep migrations non-destructive, build after meaningful changes, and confirm user-facing behavior on the current development app before moving forward.
