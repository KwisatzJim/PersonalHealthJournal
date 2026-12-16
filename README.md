# Personal Health Journal

## Why this exists
I had another concussion recently and have been having memory problems (in addition to other symptoms) that made it difficult to remember everything I should tell my doctors, Existing methods I was using like Notes weren't working very well in my condition. So I created this to provide everything I need in an easy to log fashion.

## About the app

Personal Health Journal is a local-first iPhone app for recording daily health information, symptoms, medications, notable events, and Apple Health summaries. It provides trends, clinician-oriented reports, encrypted backups, portable exports, and privacy-reviewed AI-assisted analysis.

The journal database remains the authoritative source. AI features analyze only information assembled from the database and authorized Apple Health data; they do not replace or modify those records.

## Logging symptoms

Choose **Log a Symptom**, select a symptom and severity, then tap **Save**. Each save records the current date and time. You can log the same symptom again at any time, even if an older entry never had an end date. To record a past symptom, use **Historical Entry**. To correct a time, severity, or note, use **History**.

Trends shows individual ratings. Older entries retain their recorded updates and end dates. You can back up repeated entries and restore them with this version. Older versions may reject those backups because they checked for overlapping episodes.

## Personal Health Insights

On Home, tap **Personal Health Insights** to review the last seven completed days or the preceding seven. Today stays in the timeline until tomorrow. Tap a symptom, mental effort, medication changes or an Apple Health measure to see the dated records behind it.

- Home highlights the symptom logged on the most days. Repeated logs count once toward the day total. Each available severity rating contributes to the average, including separate updates and positive Daily Check-In ratings.
- Mental effort counts days marked “Significant difficulty” or “Had to stop activity.” Medication changes include logged starts, stops and dose changes.
- Sleep and resting heart rate appear when readings are available. Each recorded day contributes equally. When Health groups multiple resting heart rate readings together, the journal uses each reading’s end date. A previous average appears alongside the current average only when both weeks have seven recorded days and neither has limited history.

The summary runs locally without AI or new Health permissions. Missing entries do not mean you were symptom-free.

## Recovery and Function

Open **Trends → Recovery and Function**. Choose 7, 30, 90, 180 or 365 completed days to see the recent period beside the preceding period of the same length. Today is excluded. Each measure has its own scale, recorded-day count and average. Tap a measure to see its chart and expand **Daily values** for exact dates.

- Cognition and neurological symptoms use the highest recorded severity for each symptom on each day. A check-in rating of zero counts. Unrecorded days stay blank.
- Mental effort, impact on normal activities, mood, anxiety and energy each use their own check-in ratings. The description above each chart explains its scale.
- Walking speed and steadiness use readings on the day each measurement ended. Time asleep includes naps in the full 6 p.m. to 6 p.m. sleep day. Manual assessment results remain separate from Health readings.
- Medication starts, stops and dose changes appear as separate counts. Expand a change type to see the medication names and dates.

The dashboard calculates a difference between averages only when both periods have readings every day and neither has a history restriction. The direction describes the recorded values. There is no overall recovery score. The dashboard works locally without AI and only reads Apple Health measurements already shared with the journal.

## Ask about your journal

Open **Reports → Ask About My Data** and type a question in English or tap an example. When **Answer from my journal** appears, the app can calculate the answer on your iPhone. Tap **Supporting records** to review the dates, recorded ratings and available symptom notes behind a finding.

- “When did I first log dizziness?” searches all recorded dates. The answer gives the first journal record, which may be later than symptom onset.
- “Which days did I log headaches between 2026-03-07 and 2026-03-09?” includes both dates. You can also ask about yesterday, last month or the past two weeks.
- “How often did I log headaches last month?” shows distinct days and individual entries. Counts default to 30 days through today. Ask “How many times have I ever logged headaches?” to search the full journal.
- “How have my headaches changed over the past three months?” compares average daily peak severity with the preceding period. Rolling change questions use completed days and default to 30 days. You can also ask about mood, energy, mental effort, functional impact or sleep duration.
- “What changed after a dose change?” lets you pick a logged medication start, stop or dose change. The app compares up to 30 completed days on each side, excluding the event day and today. A difference cannot establish its cause.

If a custom symptom shares a name with a measurement, use specific wording such as “Has my sleep duration improved?” or “When did I first log sleep?” The journal skips the local answer when both meanings fit.

A check-in rating of zero counts for severity comparisons and is excluded from symptom occurrence counts. Missing days stay missing. A numerical difference requires complete daily coverage. Sleep answers use the full evening-to-evening Apple Health sleep day, including naps.

Local calculations use structured records without reading free text for matches or calling an AI provider. For questions outside the supported wording, **Determine Relevant Data** prepares a separate analysis with a privacy preview. Its summaries cover two 30-day periods, and the reviewed excerpts may include older records. Check that the proposed data fits your question before continuing.

## Compare symptoms and health

Open **Trends → Compare Symptoms & Health**. Archived symptoms remain available for comparisons. Choose 7, 30 or 90 days, then select mood or a symptom and a factor. **Review paired days** shows each date and both values behind the averages.

- The journal uses the highest recorded symptom severity on each date, including updates to older logs. A check-in rating of “None” counts as zero. A missing rating stays missing.
- Journal comparisons include today. Compare mental effort, functional impact, stressful events, life events or logged medication starts, stops and dose changes. A day without a logged event may still have had one.
- Apple Health comparisons use completed days. Choose prior-night sleep, steps, exercise time, resting heart rate, heart rate variability, walking speed or walking steadiness. Prior-night sleep counts sleep from 6 p.m. the previous evening through noon on the rating date, excluding afternoon naps. Heart and mobility readings are paired on their end date. A multi-day walking steadiness estimate contributes to just one date.
- Health comparisons use only dates with both a rating and a reading. The middle reading (median) separates lower from higher values. Equal displayed readings stay together. Check how many days support each average. One group alone cannot show a difference.

These comparisons run locally. They describe associations and cannot establish what caused a symptom. To enable walking steadiness, use **Settings → Health Data → Mobility & Fitness**.

## Mobility and fitness

Open **Settings → Health Data → Mobility & Fitness**. Choose Walking Steadiness, Recorded Falls, Six-Minute Walk Distance, Cardio Fitness (VO₂ Max) or One-Minute Heart Rate Recovery. Tap **Request Read Access** for each measurement you want to share. The general Apple Health request stays unchanged.

Choose 30, 90 or 365 days to review readings by start date, newest first. Each fall record shows its own count because records can overlap. This screen does not detect falls or send alerts. The app leaves these readings in Apple Health and shows when access limits the history available.

## Manual assessments

Choose **Log Event → Manual Assessments → Record an Assessment** or open Manual Assessments from Health Data. Select the assessment type and date, then type the result with its units. Tap a saved result to edit it or swipe to delete. You can also use **History → Filter → Assessments**. No Apple Health connection is required.

Manual results stay separate from life events, reports and AI requests. They are included in encrypted backups and in unencrypted portable exports, including a separate `data/manual-assessments.csv` file. Backups containing assessments require this version or newer to restore. Older versions cannot distinguish these records from life events. Ordinary backups retain their previous format.

## Apple Health sleep and history

Each sleep day runs from 6 p.m. the previous evening to 6 p.m. on the displayed date. Sleep before and after midnight counts toward the same day. Overlapping records count once. Health Data shows total time asleep, while Trends and reports show the average across days with recorded sleep. The day count tells you how much data contributed.

On iOS 27 or later, Apple Health can limit how far back the journal can read each measurement. “Partial history” means that limit shortened the selected period. Sleep, daily steps and daily exercise averages skip the first day if the limit cuts through it. Activity averages use Apple Health’s daily totals across sources. Home shows blood pressure only when both numbers belong to the same reading. Missing readings stay missing. Check the coverage of both periods before comparing them.

The reviewed analysis option in Ask About My Data reads separate sleep summaries for the last 30 days and the preceding 30 days when the selected datasets include sleep. You can review both periods before continuing.

## Laboratory results

Open **Reports → Laboratory Results** or **Settings → Health Data → Laboratory Results**. Connect a participating healthcare provider in Apple Health, then tap **Request Lab Results Access** in the journal. This optional, read-only request is separate from other Health permissions. You can use the rest of the journal without connecting a provider.

Search by test name or source. Each supported result shows its reported value, units when supplied, status, source, date information and reference ranges. A panel can contain several separately selectable results. The app displays the source information without interpreting results or converting units.

- For a standalone PDF, check the results you want, tap **Review Selected Results**, then **Generate PDF**.
- In **Appointment Preparation**, **Primary Care Report** or **Complete Report**, tap **Choose Lab Results**. Check individual results, review them and tap **Include in Report**. Review the selected results in the report before exporting.
- Date-based reports use the source calendar day of a linked specimen collection when available, otherwise the observation date or start of the observation period. An issue date or the date Health received a record does not establish a collection date. Results without a usable day are available only in the standalone report.
- Changing the report dates or sending the app to the background clears the lab selection. After an interruption, review your choices again before sharing.

This feature reads supported FHIR Observation records. Some providers, record formats and regions may be unavailable. Check the original record in Health for missing details. Lab results stay in memory and are excluded from the journal database, backups, portable exports and AI requests. A PDF you choose to share or save contains the selected lab information.

## Appointment preparation

Open **Reports → Appointment Preparation** and set **Last visit**. The starting range is 30 days through today. You can choose a date or use a saved Primary Care or Psychiatry visit date. The visit day and today are included.

- **Add Question** saves a question on your device. Tap its pencil to edit or delete it. Saved questions stay available across visits and also appear under **History → Filter → Appointment Questions**.
- Choose symptoms, daily function, medication changes, recorded dose periods and life events. Ratings show the preceding period of equal length for context. A first positive rating is the first one recorded in this journal. Unrecorded days are excluded.
- Turn on **Show Apple Health summaries** to review available measurements for these dates. This step uses existing access and is optional.
- Select individual items or a whole section. Nothing starts checked. Selected event and medication notes appear in full. Changing the visit date keeps only your question selections.
- Tap **Review Selection** to see exactly what will be included. Use **Back** to make changes or **Generate PDF** to open the iOS share sheet.

Preparation runs on the device without AI. Saved questions stay out of other reports and AI requests. Encrypted backups containing questions require this version or newer. Unencrypted portable exports include them in the complete JSON and a separate `data/appointment-questions.csv` file.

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

The original implementation plan is complete through Phase 51. The eight additional Apple Health and journal insights phases are implemented. See [the roadmap](ROADMAP.md) for the remaining physical iPhone checks.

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

## Clinical records setup

The app target includes the HealthKit Clinical Health Records capability and a Health Records usage description. Use a provisioning profile that supports this capability for a physical iPhone. Before App Store submission, verify the privacy policy URL and clinical-record disclosure. See [Apple’s Health Records setup](https://developer.apple.com/documentation/healthkit/accessing-health-records).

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
