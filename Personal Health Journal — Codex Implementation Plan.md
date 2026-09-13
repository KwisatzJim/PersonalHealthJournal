# Personal Health Journal
## Codex Implementation Plan

## 1. Purpose of This Plan

This plan translates the approved Product Specification into a sequence of small, testable implementation milestones for Codex.

The application is a private, personal iPhone app.

It is not intended for:

- App Store distribution
- GitHub publication
- multiple users
- commercial deployment

The priorities are:

1. reliability
2. preservation of personal health data
3. simple low-effort daily use
4. privacy
5. incremental implementation
6. maintainable architecture

Codex must not attempt to implement the entire application at once.

---

# 2. Instructions for Codex Throughout the Project

Follow these rules for every phase.

## Work Incrementally

Implement only the currently requested milestone.

Do not proactively build later phases unless a small architectural preparation is clearly necessary.

## Preserve Working Code

Prefer small targeted changes.

Do not replace large working sections merely because another architecture might be cleaner.

## Compile Frequently

After meaningful changes:

1. build the project
2. fix compiler errors
3. report what was changed
4. identify what should be manually tested

## Do Not Destroy User Data

Once persistent test or real data exists:

- never delete the database automatically
- never reset persistent storage as a migration strategy
- never silently replace existing records
- use explicit schema migrations

## No Sensitive Debug Logging

Never print or log:

- journal text
- symptom notes
- medication details
- HealthKit measurements
- AI prompts containing health information
- generated medical summaries

Diagnostic logs should contain only technical information necessary for development.

## Keep UI Low-Effort

Favor:

- obvious controls
- large tap areas
- clear labels
- predictable navigation
- minimal typing

Avoid:

- complicated gestures
- hidden actions
- unnecessary animations
- dense screens

## Document Important Decisions

When introducing an architectural component, briefly document why it exists.

Do not create excessive documentation for trivial code.

---

# 3. Technical Baseline

Use:

- Swift
- SwiftUI
- current stable Xcode supported by the development Mac
- current iOS deployment target appropriate for the user's iPhone
- HealthKit
- Swift Charts where useful
- Apple's native PDF / Share Sheet facilities
- Apple's standard LocalAuthentication framework for optional Face ID

For persistence, prefer a native Apple persistence technology suitable for structured relational data and schema evolution.

SwiftData is acceptable if its migration and relationship capabilities satisfy the application's requirements.

If Codex determines Core Data is materially safer for the required long-term migrations and relationships, explain the reason before changing direction.

Do not introduce third-party dependencies unless they solve a clear problem that cannot reasonably be solved with Apple frameworks.

---

# 4. Architecture

Keep responsibilities separated.

Suggested conceptual layers:

```text
SwiftUI Views
      │
      ▼
View Models / Observable State
      │
      ▼
Application Services
      │
      ├── Persistence
      ├── HealthKit
      ├── Statistics
      ├── Reports
      ├── AI
      └── Backup / Export
```

Views should not directly contain complex persistence, HealthKit, report-generation, or AI logic.

Do not over-engineer this into dozens of abstractions before they are needed.

---

# 5. Phase 0 — Project Creation

## Objective

Create the clean iOS application project and verify installation on the user's iPhone.

## Tasks

Create a SwiftUI iOS application.

Use a temporary working name if the final product name has not been chosen.

Configure:

- development team
- bundle identifier
- minimum deployment target
- automatic signing

Do not add HealthKit yet.

Create only the minimal app shell.

## UI

Initial screen:

```text
Personal Health Journal

Development Build

It works.
```

## Acceptance Test

The project must:

- compile without errors
- launch in the iOS Simulator
- install and launch on the user's physical iPhone using the free developer account

## Stop Condition

Stop after successful physical-device launch.

Do not proceed automatically.

---

# 6. Phase 1 — App Navigation and Home Screen

## Objective

Build the basic application shell without implementing health data entry.

## Main Areas

Create navigation for:

- Home
- History
- Trends
- Reports
- Settings

Home should display placeholder actions:

```text
Daily Check-In

Log a Symptom

Log Event
```

Today's activity section may initially say:

> No entries today.

## Requirements

Navigation should be straightforward and native to iOS.

Avoid complicated custom navigation systems.

## Acceptance Tests

Verify:

- each main area can be reached
- returning Home works predictably
- navigation remains usable on the physical iPhone
- Dynamic Type does not immediately break layouts

Stop here.

---

# 7. Phase 2 — Persistence Foundation

## Objective

Introduce durable local storage before adding meaningful health data.

## Initial Models

Create only what is needed for the first working feature.

Recommended initial entities:

### DailyCheckIn

Fields may include:

- id
- entryDate
- createdAt
- modifiedAt
- mood
- anxiety
- energy
- irritability
- overwhelmed
- motivation
- functionalImpact
- mentalEffortTolerance
- notes

All health-response fields should allow absence.

Do not force a value merely because a UI control exists.

## Requirements

The persistence layer must support:

- create
- read
- update
- delete

Do not implement cloud synchronization.

## Development Safety

Establish schema/version strategy now.

Document how future migrations will occur.

## Acceptance Tests

Create a temporary development screen or test mechanism that:

1. saves a DailyCheckIn
2. closes the app
3. relaunches it
4. confirms the record still exists
5. edits it
6. confirms the edit persists

Do not proceed until persistence survives an app restart.

---

# 8. Phase 3 — Daily Check-In: Mood and Mental State

## Objective

Build the first genuinely usable feature.

## Screen

Daily Check-In must allow the user to select the date.

Default:

> Today

Support historical dates from the beginning.

Initial fields:

- Overall Mood
- Anxiety
- Energy
- Irritability
- Feeling Overwhelmed
- Motivation / Interest

Every field is optional.

## Scale Consistency

Use clearly labeled limited scales rather than arbitrary sliders with vague meaning.

Examples:

Mood:

```text
Very Low
Low
Neutral
Good
Very Good
```

Anxiety:

```text
None
Mild
Moderate
Severe
```

## Save Behavior

Saving should:

- validate only truly required metadata
- persist the check-in
- show brief confirmation
- return to Home

## Editing

If a check-in already exists for the selected day, opening it should edit the existing record rather than silently creating duplicates.

## Acceptance Tests

Test:

- today's entry
- backdated entry
- partial entry with only Mood
- entry with several fields skipped
- edit existing check-in
- app restart
- saved values survive

Stop here.

---

# 9. Phase 4 — Daily Notes and Functioning

## Objective

Complete the basic Daily Check-In.

Add:

### Functional Impact

Options:

- None
- A little
- Moderately
- A lot
- Unable to do normal activities

### Mental Effort Tolerance

Options:

- Normal
- Some difficulty
- Significant difficulty
- Had to stop activity

### Notes

Optional multiline text.

Use standard iOS text entry so keyboard dictation works naturally.

## Draft Preservation

If practical, preserve unfinished Daily Check-In state while navigating away.

Do not create complex draft synchronization yet.

## Acceptance Tests

Verify:

- optional note persists exactly
- dictation-generated text behaves like typed text
- functionality values persist
- partial forms save successfully
- backdated entries still work

---

# 10. Phase 5 — Symptom Catalog

## Objective

Create configurable symptoms before implementing episodes.

## Symptom Model

Each symptom definition should support:

- id
- name
- category
- builtIn or custom
- favorite
- sortOrder
- optional HealthKit mapping identifier
- active/inactive state

Initial categories:

- Cognitive
- Neurological / Sensory
- General Physical
- Custom

Seed initial symptom definitions from the Product Specification.

Do not automatically create health observations when seeding the catalog.

## User Features

Allow:

- favorite/unfavorite
- reorder favorites
- add custom symptom
- rename custom symptom
- hide/archive custom symptom if no longer wanted

Avoid deleting a symptom definition if historical events reference it.

## Acceptance Tests

Create custom symptom:

> Difficulty finding words

Favorite it.

Restart app.

Confirm:

- symptom still exists
- favorite status remains
- ordering remains

---

# 11. Phase 6 — Symptoms in Daily Check-In

## Objective

Attach symptom severity observations to a Daily Check-In.

Favorites should appear first.

Severity:

- None
- Mild
- Moderate
- Severe

Important distinction:

An untouched symptom should not necessarily be treated as a deliberate `None`.

Represent:

- not answered
- explicitly none
- mild
- moderate
- severe

as distinct states if feasible.

## Acceptance Tests

Create a daily entry containing:

- headache = severe
- fatigue = moderate
- dizziness untouched
- nausea explicitly none

Confirm that the persistence layer preserves those distinctions.

---

# 12. Phase 7 — Standalone Symptom Episodes

## Objective

Implement the quick Log a Symptom workflow.

## Start an Episode

User selects symptom.

Then selects:

- severity
- start date/time
- happening now or already ended
- optional note

No severity is preselected.

## Data Model

Suggested concepts:

### SymptomEpisode

- id
- symptomDefinition
- startDate
- endDate optional
- createdAt
- modifiedAt
- notes optional
- patientMarkedForReport

### SymptomChange

- id
- episode
- timestamp
- severity
- note optional

Starting an episode should normally create the initial SymptomChange.

## Acceptance Tests

Create:

> Headache  
> Sep 11, 9:15 AM  
> Mild

Confirm persistence after restart.

---

# 13. Phase 8 — Ongoing Symptom Changes

## Objective

Represent a symptom changing during the day.

From an ongoing episode support:

- Change Severity
- Add Note
- Mark Ended

Example:

```text
9:15 AM  Mild
1:30 PM  Severe
4:45 PM  Moderate
7:10 PM  Ended
```

Do not create four unrelated headaches.

## Derived Values

The application should be able to calculate locally:

- total episode duration
- highest severity
- current severity
- number of severity changes

## Acceptance Tests

Create the example above.

Confirm:

- one episode
- three severity observations
- one end time
- correct duration
- correct peak severity

---

# 14. Phase 9 — Today's Timeline

## Objective

Make Home immediately useful.

Today's section should display:

- check-ins
- symptom starts
- symptom severity changes
- symptom endings

in chronological order.

Tapping an item should open appropriate detail/edit UI.

## Acceptance Tests

Create several entries with different times and ensure the displayed order is correct.

---

# 15. Phase 10 — Medication Data Model

## Objective

Introduce medications without building medication reminders.

## Medication

Fields:

- name
- notes
- active status

## Medication Dose Period

Fields:

- medication
- dose text
- frequency text
- startDate
- endDate optional

Never overwrite old dose periods when dosage changes.

## Medication Event

Types:

- missed dose
- late dose
- PRN dose
- medication started
- medication stopped
- dose changed
- suspected side effect

Support historical dates/times.

## Acceptance Tests

Create:

```text
Medication A

50 mg
May 1 – Jun 14

75 mg
Jun 15 – Aug 20

100 mg
Aug 21 – present
```

Confirm earlier values remain after current dose is edited.

---

# 16. Phase 11 — Context and Life Events

## Objective

Implement non-medication events.

Categories:

- stressful event
- illness
- injury/fall
- unusual physical activity
- unusual mental effort
- poor sleep
- work
- family
- relationship
- medical
- financial
- loss/grief
- positive event
- other

Fields:

- date/time
- category
- impact/severity when relevant
- note
- patientMarkedForReport

## Quick Log

Add a few configurable/common quick actions such as:

- Poor Sleep
- High Stress
- Missed Medication
- Very Active

Do not overbuild customization initially.

---

# 17. Phase 12 — Unified History / Timeline

## Objective

Create a chronological history across all local data.

Include:

- Daily Check-Ins
- symptoms
- medications
- medication events
- context/life events

Support:

- date navigation
- filtering
- editing
- deletion

Apple Health entries are not required yet.

## Acceptance Tests

Enter events across several historical dates.

Confirm:

- correct grouping by date
- correct chronological ordering
- editing doesn't change unrelated records
- deletion removes only selected item

---

# 18. Phase 13 — Patient-Marked Observations

## Objective

Allow the user to flag important items for the next report.

Support:

> Include in Next Report

for:

- symptom episode notes
- journal notes
- context/life events
- medication events

The marker should be visible in History.

Do not automatically clear markers yet unless deliberately designed later.

---

# 19. Phase 14 — Historical Manual Backfill

## Objective

Ensure historical data entry is comfortable before introducing AI import.

Add convenient flows for entering previous:

- Daily Check-Ins
- Symptoms
- Medication events
- Context events
- Notes

Date selection must be obvious.

The UI must not repeatedly force the user back to today's date while entering a sequence of historical logs.

Consider a:

> Continue adding entries for this date

workflow.

## Acceptance Test

Manually enter several days of old Notes-derived observations.

Confirm reports and timelines can see them like normal data.

---

# 20. Phase 15 — Local Statistics Engine

## Objective

Create deterministic analysis independent of AI.

Implement reusable functions for:

- count
- frequency
- mean
- median
- range
- symptom-day counts
- severity distribution
- episode duration
- peak severity
- period-over-period changes
- data completeness

Standard ranges:

- 7 days
- 30 days
- 90 days
- custom

Do not add correlation claims yet.

## Testing

Unit-test calculations independently from the UI.

Use known synthetic datasets with predictable results.

---

# 21. Phase 16 — Trends UI

## Objective

Present local statistics visually.

Use Swift Charts where appropriate.

Initial Trends screen should show:

- Mood average
- previous-period Mood average
- frequent symptoms
- sleep placeholder until HealthKit arrives
- functional-impact frequency

Individual symptom screen:

- days reported
- moderate/severe days
- average severity
- longest episode
- chart over time

Keep charts simple.

Avoid visually overwhelming dashboards.

---

# 22. Phase 17 — Local Comparison Engine

## Objective

Allow two variables to be compared without AI.

Initial comparison support should focus on local app data.

Examples:

- Mood vs Stress
- Headache vs Mental Exertion
- Fatigue vs Functional Impact

After HealthKit integration, extend to:

- Headache vs Sleep
- Mood vs Activity
- Fatigue vs HRV

## Language

Use:

> Association

or:

> Comparison

Never label local relationships as causal.

Always show sample size.

---

# 23. Phase 18 — HealthKit Capability Setup

## Objective

Introduce HealthKit carefully.

Add required HealthKit capability and privacy descriptions.

Create a dedicated `HealthKitService`.

Do not scatter HealthKit queries throughout SwiftUI views.

## Initial Permission Scope

Begin with a very small test set:

- Sleep
- Step Count

Read-only initially.

## Acceptance Test

On physical iPhone:

1. request permission
2. authorize selected categories
3. retrieve a recent period
4. display simple values
5. confirm refusal does not crash or block the application

Stop before expanding HealthKit.

---

# 24. Phase 19 — HealthKit Read Expansion

## Objective

Add approved categories incrementally.

Potential categories:

- sleep analysis
- State of Mind
- heart rate
- resting heart rate
- HRV
- walking heart-rate average
- blood pressure
- steps
- distance walking/running
- active energy
- exercise time
- stand time
- workouts
- weight
- BMI
- oxygen saturation
- respiratory rate
- daylight exposure
- mindful minutes
- useful walking metrics

Each query should tolerate:

- no permission
- no data
- partial data
- device-specific absence

Missing values remain missing.

---

# 25. Phase 20 — Data Sources Screen

## Objective

Show the user what information is available.

For selected date range display:

```text
YOUR LOGS

Daily Check-Ins      27 days
Symptom Events       43
Medication Events     2

APPLE HEALTH

Sleep                30 days
HRV                  29 days
Blood Pressure        4 readings
Weight                1 reading
```

This screen is about data availability, not health interpretation.

---

# 26. Phase 21 — HealthKit in Timeline and Trends

## Objective

Integrate HealthKit summaries into existing views without copying everything into local storage.

Timeline may show selected daily summaries such as:

- sleep
- State of Mind
- notable manually entered measurements

Avoid inserting hundreds of heart-rate measurements into the timeline.

Trends may now use HealthKit data for:

- sleep
- activity
- cardiovascular metrics
- weight

---

# 27. Phase 22 — HealthKit Writing: Proof of Concept

## Objective

Prove HealthKit writing safely with one supported symptom.

Start with:

> Headache

Add explicit setting:

> Save compatible symptoms to Apple Health

Default may be off during development.

Write one confirmed symptom event and verify it appears in Apple Health.

## Acceptance Test

The saved HealthKit sample must:

- use correct timestamp
- use correct category/severity mapping
- appear in Apple Health
- not duplicate unexpectedly when editing local data

Do not enable all symptoms yet.

---

# 28. Phase 23 — HealthKit Symptom Mapping

## Objective

Expand writing only to validated mappings.

For each supported local symptom, define explicit mapping.

Examples may include:

- Headache
- Dizziness
- Fatigue
- Nausea

Never infer a mapping merely because names sound similar.

Custom symptoms remain local unless explicitly mapped.

---

# 29. Phase 24 — State of Mind Integration

## Objective

Integrate Overall Mood with HealthKit State of Mind where appropriate.

Keep local Daily Check-In values authoritative for the application's own reports.

Avoid destroying or overwriting historical mood records in either direction.

Test:

- reading existing State of Mind
- optional writing
- duplicate handling
- permission denial

---

# 30. Phase 25 — Report Data Engine

## Objective

Generate structured report data locally before worrying about PDFs or AI.

Create report models for:

- Psychiatry Report
- PCP Report
- Complete Report

Each report should include:

- date range
- coverage/completeness
- relevant statistics
- notable events
- patient-marked observations
- HealthKit summaries where authorized

No AI required.

---

# 31. Phase 26 — Psychiatry Report UI

## Objective

Generate concise psychiatrist-oriented summary.

Target:

1–2 pages worth of content.

Emphasize:

- mood
- anxiety
- energy
- irritability
- motivation
- sleep
- cognition
- mental-effort tolerance
- functioning
- medication events
- marked observations

Provide on-screen preview first.

---

# 32. Phase 27 — PCP Report UI

## Objective

Generate concise primary-care summary.

Target:

1–2 pages.

Emphasize:

- symptom frequency
- physical symptoms
- neurological/cognitive symptoms
- functioning
- sleep
- activity
- selected cardiovascular trends
- weight where useful
- medication events
- marked observations

Avoid raw measurement dumps.

---

# 33. Phase 28 — Complete Report

## Objective

Combine the psychiatry and PCP views without creating an enormous document.

Target:

2–4 pages.

Allow optional sections:

- journal excerpts
- life events
- detailed appendix

---

# 34. Phase 29 — Local PDF Export

## Objective

Convert report preview into a local PDF.

Requirements:

- readable typography
- page headers
- date range
- clear section titles
- page numbers if practical
- charts remain legible
- no content cut off

Use Apple's sharing facilities.

Flow:

```text
Report Preview
      ↓
Generate PDF
      ↓
Share Sheet
```

Test:

- Save to Files
- AirDrop if available
- print preview

---

# 35. Phase 30 — Backup Foundation

## Objective

Protect the local database before AI work begins.

Implement:

- manual backup
- backup metadata
- last successful backup date
- restore validation

Use an encrypted archive or appropriately protected backup format.

Do not assume a backup worked merely because a file operation started.

## Acceptance Test

1. create test records
2. back up
3. add/change more data
4. restore backup
5. verify original backed-up state returns correctly

Use development data for destructive restore testing.

---

# 36. Phase 31 — iCloud Drive Backup

## Objective

Allow personal encrypted backups to iCloud Drive.

The application must continue working if:

- iCloud is unavailable
- user declines iCloud
- network is unavailable
- backup fails

Show:

- last success
- most recent failure if relevant

Consider automatic backup after significant changes, but avoid excessive write activity.

---

# 37. Phase 32 — Portable Export

## Objective

Make the data independent of the application.

Generate:

### CSV

Separate files for major record categories.

### JSON

One complete structured export.

Include:

- format version
- export timestamp
- schema documentation or README

Do not include Apple Health's entire raw database.

Only export app-owned records and explicitly chosen derived summaries.

---

# 38. Phase 33 — Import / Restore Validation

## Objective

Ensure exported data can actually be reconstructed.

A backup feature that has never been restore-tested is incomplete.

Test:

- custom symptoms
- symptom episode relationships
- severity history
- medication dose history
- original historical notes
- patient-marked entries

No silent record dropping is acceptable.

---

# 39. Phase 34 — Historical AI Import Prototype

## Objective

Only now introduce AI, initially for importing old Notes logs.

Do not start with general health analysis.

Workflow:

1. User pastes historical note.
2. User supplies date.
3. App constructs minimal request.
4. AI proposes structured observations.
5. App clearly marks uncertain values.
6. User reviews.
7. Nothing is persisted until Save.

Preserve original note exactly.

---

# 40. Phase 35 — AI Service Architecture

## Objective

Create a dedicated AI layer.

The AI service must not directly access persistence or HealthKit arbitrarily.

Instead:

```text
Database / HealthKit
        ↓
Local Analysis
        ↓
AI Request Builder
        ↓
Privacy Preview
        ↓
User Approval
        ↓
AI Service
```

Never place secret API credentials directly in source code intended to remain on the device if the chosen integration method makes that insecure.

Before implementation, verify the current recommended OpenAI API/authentication architecture for a personal iOS app.

---

# 41. Phase 36 — AI Privacy Preview

## Objective

Before any health-related AI request, show the payload in understandable form.

Display categories being shared.

Example:

```text
This analysis will include:

Daily check-in summaries
Mood statistics
Symptom statistics
Sleep summaries
Medication events

Journal text:
Not included

Raw Apple Health measurements:
Not included
```

Require explicit Continue.

Do not provide a setting to bypass preview in v1.

---

# 42. Phase 37 — AI Analysis

## Objective

Implement AI interpretation of locally calculated summaries.

Initial focus:

- Last 7 days
- Last 30 days
- Custom period
- Since Last Appointment

Focus choices:

- Overall
- Mood
- Physical Symptoms
- Cognitive Symptoms
- Sleep
- Medication Changes

AI should receive primarily local aggregates.

---

# 43. Phase 38 — AI Guardrails

## Objective

Make medical-analysis behavior explicit and testable.

System instructions should require:

- no diagnosis based on logs
- no causal claims from correlation
- no independent medication-adjustment advice
- uncertainty acknowledgment
- sample-size awareness
- data-completeness awareness
- distinction between user logs and HealthKit
- no characterization of absent data as normal
- no exaggeration of trivial changes

Create development test prompts designed to challenge each rule.

---

# 44. Phase 39 — Ask About My Data

## Objective

Allow natural-language questions.

Examples:

- Has my sleep improved?
- Are headaches more common after poor sleep?
- Which symptoms are improving?
- What changed after a dose change?
- What should I mention at my PCP appointment?

Flow:

```text
Question
   ↓
Determine relevant local datasets
   ↓
Calculate statistics locally
   ↓
Preview summarized AI payload
   ↓
AI explanation
```

Do not simply send the entire database with every question.

---

# 45. Phase 40 — AI Report Narrative

## Objective

Add optional concise narrative to reports.

Clearly label:

> AI-generated summary of recorded data

The user must be able to:

- edit it
- regenerate it
- remove it
- generate report without it

Never make the report depend on AI availability.

---

# 46. Phase 41 — Optional Face ID

## Objective

Add privacy lock.

Use LocalAuthentication.

Setting:

> Require Face ID to Open App

Default:

Off

Failure or cancellation should not corrupt app state.

Account for devices where biometric authentication is unavailable.

---

# 47. Phase 42 — Delete-All Safety

## Objective

Implement complete local-data removal deliberately.

Require strong confirmation.

Clearly state:

> This does not automatically delete data previously written to Apple Health.

Do not combine database deletion with HealthKit deletion.

---

# 48. Phase 43 — Accessibility and Cognitive-Load Review

## Objective

Review the entire application specifically for ease of use.

Evaluate:

- number of taps for Daily Check-In
- number of taps to log common symptom
- font size
- Dynamic Type
- VoiceOver labels
- contrast
- touch target size
- excessive scrolling
- confusing terminology
- information density
- whether unfinished work is lost

Reduce friction before adding more functionality.

---

# 49. Phase 44 — Data Integrity Review

## Objective

Attempt to break the database deliberately.

Test:

- app force quit during edit
- duplicate save taps
- malformed imported data
- overlapping symptom episodes
- editing old medication doses
- deleting referenced custom symptoms
- backup failure
- restore failure
- schema migration

No corruption should occur.

---

# 50. Phase 45 — Privacy Review

Audit the code for:

- `print`
- `debugPrint`
- logging frameworks
- networking payloads
- temporary files
- generated PDFs
- backups
- exported files

Verify that sensitive information is not unintentionally retained or logged.

---

# 51. Phase 46 — First Real-World Use

Before considering the project mature:

Use the app normally for several days.

Do not immediately add features.

Record friction such as:

- too many taps
- missing symptom
- confusing scale
- timeline difficult to read
- report information not useful
- repeated data entry

Then address actual usability problems rather than hypothetical ones.

---

# 52. Suggested Git / Checkpoint Strategy

Even though the project will not be published to GitHub, use local source control.

Initialize a local Git repository.

Suggested milestone commits:

```text
Phase 1: navigation shell
Phase 2: persistence foundation
Phase 3: daily check-in
Phase 7: symptom episodes
Phase 10: medication history
Phase 12: unified timeline
Phase 15: local analysis
Phase 18: HealthKit foundation
Phase 25: report engine
Phase 30: backup
Phase 34: AI import
Phase 37: AI analysis
```

Create additional commits whenever a stable milestone is reached.

Do not include:

- API keys
- generated health data
- personal exports
- backup databases

in Git.

---

# 53. First Codex Session

Do not give Codex this entire implementation plan and say:

> Build this.

Instead, provide the Product Specification for context and explicitly assign only **Phase 0**.

Suggested initial instruction:

> We are beginning development of the attached Personal Health Journal specification.
>
> Work only on Phase 0 of the implementation plan.
>
> Create a minimal SwiftUI iPhone project shell. Do not add persistence, HealthKit, AI, reports, or other application features yet.
>
> The immediate goal is simply to create a clean project that compiles, launches in the iOS Simulator, and can be installed on my physical iPhone with my existing free Apple developer account.
>
> Keep changes minimal. Explain any Xcode configuration I must perform manually. Stop once Phase 0 is complete and tell me exactly what I should test.

---

# 54. How Future Codex Sessions Should Begin

For each subsequent milestone, provide:

1. the relevant Product Specification
2. this implementation plan
3. the current phase number
4. any results/problems from the previous phase

Example:

> Continue the Personal Health Journal project.
>
> Phase 0 has been successfully tested on my iPhone.
>
> Implement only Phase 1: App Navigation and Home Screen.
>
> Preserve everything already working. Do not begin persistence or HealthKit yet.
>
> Build and test the project when finished, summarize the files changed, and give me a short manual test checklist.

---

# 55. Codex Completion Format

At the end of each phase, ask Codex to report:

```text
Completed
- ...

Files changed
- ...

Tests performed
- ...

Manual tests for me
1. ...
2. ...
3. ...

Known limitations
- ...

Next phase
- Phase X: ...
```

This provides a consistent checkpoint and reduces the risk of losing track of the project's state.

---

# 56. Core Rule

The most important instruction for Codex throughout this project is:

> Build a little, verify it works, preserve what already works, then continue.

Reliability and data preservation are more important than development speed.

---

# 57. Phase 47 — AI Architecture Refactor

Refactor AI access behind a central routing service. The routing order is local journal analysis, Apple's on-device Foundation Model when appropriate and available, Apple Private Cloud Compute for larger Apple-model work when a public SDK API is available, and ChatGPT only when configured and explicitly requested or separately approved.

Keep the journal database and HealthKit-derived data authoritative. Models receive only an approved, minimized request payload and never access persistence or HealthKit directly. A failed Apple model must fall back locally without silently transferring information to ChatGPT.

Implementation note (September 2026): Xcode 26.6 exposes `SystemLanguageModel` and `LanguageModelSession` on iOS 26, but the installed iOS 26.5 SDK does not expose `PrivateCloudComputeLanguageModel`. Keep PCC as a routed capability boundary and do not fabricate an unsupported adapter.

---

# 58. Phase 48 — AI Analysis Readability Redesign

Replace dense AI prose with calm, accessible SwiftUI sections for summary, key findings, observed data, interpretation, supporting details, limitations, and data used. Prefer typed model output and progressive disclosure while allowing conversational answers where appropriate.

---

# 59. Phase 49 — Password Manager AutoFill

Inspect the actual credential field before changing it. Use the correct password or username content type only where iOS Password AutoFill legitimately applies, preserve Keychain storage, and verify both Apple Passwords and a third-party provider when practical.

---

# 60. Phase 50 — AI Routing, Privacy, and Failure Testing

Test every provider availability state, offline behavior, explicit ChatGPT selection, malformed output, large and empty datasets, partial HealthKit access, and provider failures. Verify that routing cannot cross provider boundaries unexpectedly and that failures never mutate journal or HealthKit-derived data.

---

# 61. Phase 51 — Migration and Regression Review

Verify existing data, journal CRUD, HealthKit, AI Analysis, Ask About My Data, Settings, secure credentials, offline launch, and launch without Apple Intelligence. Do not perform a destructive database migration or remove an existing provider until its replacement has been tested.
