# Personal Health Journal  
## Product Specification / Codex Blueprint

## 1. Purpose

Create a private, personal iPhone application for recording mood, symptoms, cognitive issues, medication-related events, significant life events, and daily functioning.

The application should combine the user's manually recorded observations with selected Apple Health data to provide useful:

- daily history
- symptom timelines
- trends
- comparisons
- optional AI-assisted analysis
- psychiatry summaries
- primary-care summaries
- complete health summaries

The application is intended only for the owner's personal use.

It is **not intended for App Store distribution or GitHub publication**.

The application should prioritize:

- very low effort for everyday logging
- privacy
- local storage
- preservation of historical data
- usefulness during medical appointments
- transparent analysis
- clear distinction between observations, correlations, and medical conclusions

The application must remain useful even when AI features are disabled.

---

# 2. Core Design Principles

## Local-first

The user's own observations are stored locally on the iPhone.

Apple Health remains the authoritative source for HealthKit data.

The application should not unnecessarily duplicate the user's entire Apple Health history into its own database.

## Easy to use

The most common actions must require very little mental effort.

The app should favor:

- buttons
- preset severity choices
- remembered favorites
- sensible defaults
- optional fields
- voice dictation

over lengthy forms.

The user must never be required to complete every field.

A partial check-in is still valid.

## Preserve original observations

When free-form notes are recorded or historical Notes entries are imported, the original text should be preserved verbatim.

Structured information extracted from an existing note must remain distinguishable from the original source text.

## AI is optional

The application must function without ChatGPT or any other AI service.

Deterministic statistics and charts should be calculated locally.

AI should primarily:

- summarize
- explain
- compare
- identify possible patterns
- help formulate questions for clinicians

AI should not act as the database or primary analysis engine.

## No artificial health score

Do not create arbitrary aggregate metrics such as:

> Health Score: 72/100

Display the underlying measurements, trends, and observations instead.

---

# 3. Main Navigation

The major application areas are:

1. Home
2. Daily Check-In
3. Log Symptom
4. Log Event
5. Timeline / History
6. Trends
7. AI Analysis
8. Reports
9. Settings / Data

---

# 4. Home Screen

The home screen should be intentionally simple.

Primary actions:

- Daily Check-In
- Log a Symptom
- Log Event

Below those actions, display today's recorded activity.

Example:

```text
Good morning
Friday, September 11

[ Daily Check-In ]

[ Log a Symptom ]

[ Log Event ]

TODAY

8:14 AM   Headache — Moderate
7:45 AM   Daily Check-In
6:30 AM   Poor Sleep

History     Trends     Reports
```

Do not clutter the home screen with:

- charts
- AI output
- HealthKit statistics
- medication management
- detailed configuration

The purpose of Home is primarily to make recording information easy.

An unfinished Daily Check-In should be preserved locally so leaving and reopening the app does not discard progress.

---

# 5. Daily Check-In

The Daily Check-In is the overall daily snapshot.

Every field is optional.

A user should be able to complete only mood and one symptom if that is all they have energy to record.

The check-in must support both:

- today's date
- historical/backdated dates

## Section A — Mood and Mental State

Recommended fields:

### Overall Mood

Small, clearly labeled scale.

Example:

- 1 — Very Low
- 2
- 3 — Neutral
- 4
- 5 — Very Good

### Anxiety

- None
- Mild
- Moderate
- Severe

### Energy

- Very Low
- Low
- Moderate
- High
- Very High

### Irritability

- None
- Mild
- Moderate
- Severe

### Feeling Overwhelmed

- None
- Mild
- Moderate
- Severe

### Motivation / Interest

A small labeled scale similar to Mood.

Potential future psychiatric fields:

- emotional stability
- unusually elevated mood
- racing thoughts

Do not overcrowd the first version.

---

# 6. Daily Symptoms

The check-in should display the user's favorite/common symptoms.

Initial candidates include:

## Cognitive

- concentration difficulty
- memory difficulty
- word-finding difficulty
- mental fatigue / brain fog
- confusion or disorientation
- difficulty multitasking
- slowed thinking

## Neurological / Sensory

- headache
- dizziness / vertigo
- balance or coordination problems
- tremor / shaking
- light sensitivity
- sound sensitivity
- visual disturbance
- ringing in ears
- numbness / tingling

## General Physical

- fatigue
- pain / body aches
- weakness
- nausea
- appetite change
- digestive symptoms
- shortness of breath
- palpitations

Each symptom should use:

- None
- Mild
- Moderate
- Severe

None may be the initial visual state for common symptom rows, but an untouched field should remain distinguishable internally from a deliberately recorded "None" if useful for data-quality analysis.

Users must be able to:

- add symptoms
- remove symptoms from favorites
- reorder favorites
- create custom symptoms

Custom symptoms are first-class data and should participate in trends and reports.

---

# 7. Daily Functioning

Functional impact is important for medical summaries.

Include:

## Impact on Normal Activities

- None
- A little
- Moderately
- A lot
- Unable to do normal activities

## Mental Effort Tolerance

- Normal
- Some difficulty
- Significant difficulty
- Had to stop activity

Potential future functional measures:

- ability to work
- household activity
- social activity
- physical activity tolerance

Avoid making every one mandatory.

---

# 8. Daily Notes

Provide an optional free-form field.

Support standard iOS keyboard dictation.

Do not require proprietary speech recognition.

Example:

> Headache got worse after working on the computer for about forty minutes. Had to lie down afterward.

The note should be preserved exactly as entered.

---

# 9. Log a Symptom

This is intended for quick recording during the day.

Initial screen:

```text
Log a Symptom

FREQUENT

[ Headache ]
[ Fatigue ]
[ Concentration ]
[ Memory ]
[ Light Sensitivity ]
[ Sound Sensitivity ]
[ Dizziness ]
[ Tremor ]

OTHER

Search
+ Custom Symptom
```

Frequently used symptoms should automatically become easier to access.

---

# 10. Symptom Event

Selecting a symptom should open a lightweight event form.

Required concept:

### Severity

No severity should be preselected.

Choices:

- Mild
- Moderate
- Severe

### Time

Default:

- Now

Allow:

- custom date
- custom time
- historical entry

### Status

- Happening now
- Ended

### Optional note

Text or standard iOS dictation.

---

# 11. Ongoing Symptom Episodes

An existing symptom episode can change over time.

Example:

```text
Headache

9:15 AM   Mild
1:30 PM   Severe
4:45 PM   Moderate
7:10 PM   Ended
```

Users should be able to open an ongoing symptom from Today's Timeline and choose:

- Change Severity
- Add Note
- Mark Ended

Do not treat every severity change as an unrelated symptom.

The data model should preserve the symptom episode and its timestamped changes.

This allows future analysis of:

- episode duration
- peak severity
- time of day
- progression
- recovery

---

# 12. Custom Symptoms

Users can create arbitrary symptom categories.

Example:

> Difficulty finding words

A custom symptom can:

- be favorited
- appear in Daily Check-In
- be logged independently
- be graphed
- appear in reports
- participate in trend analysis

If an Apple Health equivalent exists, it may optionally be mapped later.

Otherwise it remains local.

---

# 13. Log Event

Events provide context around symptoms and mood.

Major categories:

## Medication Events

- missed dose
- dose taken late
- PRN / as-needed medication
- medication started
- medication stopped
- dose changed
- suspected side effect

## Context Events

- stressful event
- illness
- injury or fall
- unusual physical activity
- unusual mental effort
- poor sleep
- other

## Life Events

Possible categories:

- Work
- Family
- Relationship
- Medical
- Financial
- Loss / Grief
- Positive Event
- Other

Life events can be positive or negative.

---

# 14. Quick Event Logging

Frequently used markers should be recordable with very little effort.

Possible Quick Log actions:

```text
[ Poor Sleep ]
[ High Stress ]
[ Missed Medication ]
[ Very Active ]
```

A tap creates a timestamped event.

The user can later add detail.

---

# 15. Medication History

The app is not intended to become a complete medication-reminder application.

Maintain a basic medication list for context.

Each medication may include:

- name
- dose
- frequency
- start date
- optional end date
- notes

Dose changes must preserve history.

Example:

```text
May 1 – Jun 14      50 mg
Jun 15 – Aug 20     75 mg
Aug 21 – present   100 mg
```

Editing the current dose must never overwrite historical doses.

---

# 16. Historical / Backdated Entry

All major entry types must support historical dates.

Users should be able to create:

- historical Daily Check-Ins
- historical symptom episodes
- historical medication events
- historical life/context events
- historical notes

The app should not assume all records are entered on the day they occurred.

---

# 17. Historical Notes Import

Provide a dedicated:

> Import Historical Logs

workflow.

This is intended for importing health/mood notes written before the app existed.

Initial workflow:

1. User selects the original date.
2. User pastes an existing Notes entry.
3. AI optionally analyzes the entry.
4. AI proposes structured values.
5. User reviews everything.
6. Nothing is saved until explicitly confirmed.

Example:

```text
Review Imported Entry

Mood
Low (2/5)                    ✓

Headache
Severe                       ✓

Light sensitivity
Moderate                     ✓

Concentration difficulty
Moderate (?)                 Review

Original note
Preserve verbatim            ✓

[ Edit ]         [ Save ]
```

AI extraction must never silently convert prose into health records.

The user must approve the structured interpretation.

The original imported text must remain preserved.

---

# 18. Apple Health Integration

The application should use HealthKit.

Apple Health should remain the authoritative source for Apple Health measurements.

Do not copy the entire HealthKit database into the app's local SQLite database.

Query the requested time period when necessary.

---

# 19. Apple Health Data to Read

Request only data that has a clear purpose.

Potential categories include:

## Sleep

- sleep duration
- sleep stages when available
- sleep timing

## Mental Health

- State of Mind

## Cardiovascular

- heart rate
- resting heart rate
- heart-rate variability
- walking heart-rate average
- blood pressure

## Activity

- steps
- walking/running distance
- active energy
- exercise time
- stand time
- workouts

## Body Measurements

- weight
- BMI where available

## Other potentially useful signals

- oxygen saturation
- respiratory rate
- time in daylight
- mindful minutes
- walking metrics

Missing data is simply missing.

The app must never infer a normal value because data is absent.

---

# 20. Apple Health Writing

The app may optionally write compatible records back to HealthKit.

Setting:

> Save compatible symptoms to Apple Health

Examples:

```text
Headache      → Apple Health Headache
Dizziness     → Apple Health Dizziness
Fatigue       → Apple Health Fatigue
Nausea        → Apple Health Nausea
```

Custom symptoms without a HealthKit equivalent remain local only.

---

# 21. State of Mind

Where appropriate, the user's Overall Mood may integrate with Apple's State of Mind HealthKit records.

Other psychiatric observations remain local.

Example:

```text
Overall Mood      → HealthKit State of Mind
Anxiety           → Local
Energy            → Local
Irritability      → Local
Motivation        → Local
Notes             → Local
```

---

# 22. Apple Health Permission Settings

Provide a clear settings page showing requested categories.

Example:

```text
APPLE HEALTH

READ

✓ Sleep
✓ State of Mind
✓ Heart Rate
✓ HRV
✓ Blood Pressure
✓ Activity
✓ Workouts
✓ Weight
✓ Oxygen Saturation
✓ Respiratory Rate
✓ Time in Daylight
✓ Mindful Minutes

WRITE

✓ State of Mind
✓ Supported Symptoms

[ Manage Health Permissions ]
```

Actual authorization remains controlled by HealthKit and iOS.

---

# 23. Data Sources Screen

Provide a screen showing what evidence is available for analysis.

Example:

```text
Data Available for Analysis
Last 30 Days

YOUR LOGS

27 Daily Check-Ins
43 Symptom Events
6 Significant Events
2 Medication Events

APPLE HEALTH

Sleep              30 days
Heart Rate         30 days
HRV                 29 days
State of Mind      18 days
Blood Pressure      4 readings
Weight              1 reading
Oxygen Saturation   No data
```

This helps the user understand how complete an analysis actually is.

---

# 24. Timeline / History

Provide a chronological personal timeline.

Example:

```text
September 8

7:32 AM
Sleep — 5h 21m

8:10 AM
Daily Check-In
Mood 2/5
Energy Low

9:35 AM
Headache — Mild

11:40 AM
Mental Exertion — Significant

12:15 PM
Headache → Severe

12:22 PM
Concentration — Severe

2:45 PM
Rested

3:30 PM
Headache → Moderate

6:50 PM
Headache — Ended
```

Timeline entries should clearly indicate source:

- User Log
- Apple Health
- Medication Event
- Life Event

Users should be able to filter the timeline.

---

# 25. Trends

Basic trends must be calculated locally.

Standard date ranges:

- 7 days
- 30 days
- 90 days
- Custom
- Since Last Appointment

Example overview:

```text
Mood
Average: 3.2 / 5
Previous period: 2.8 / 5

Sleep
Average: 6h 34m
Previous period: 6h 51m

Most Frequent Symptoms

Headache                  18 days
Fatigue                   16 days
Concentration difficulty  14 days
Memory difficulty         11 days
Light sensitivity          9 days
```

---

# 26. Individual Symptom Trends

Example:

```text
Headache — 30 Days

Days reported            18 / 30
Moderate/severe          11 days
Average severity         1.7
Longest episode          8h 20m
```

Display graphs when useful.

Possible association section:

```text
Possible Associations

Short sleep             +38%
High-stress days        +27%
High mental exertion    +21%
```

Use language such as:

> Possible association

Never:

> Cause

---

# 27. User-Driven Comparisons

Users should be able to compare two variables without AI.

Examples:

- Headache vs Sleep
- Mood vs Sleep
- Mood vs Activity
- Concentration vs Sleep
- Fatigue vs HRV
- Mood vs Stressful Events
- Headache vs Mental Exertion

Example:

```text
Headache vs Sleep

Average headache severity

< 6 hours       2.3
6–7 hours       1.8
7+ hours        1.2

Days with both measurements: 24
```

Always include sample size where meaningful.

---

# 28. Local Statistical Analysis

Whenever possible, calculate locally:

- frequency
- averages
- medians
- ranges
- severity distributions
- episode duration
- changes over time
- rolling averages
- period-over-period comparisons
- simple associations
- data completeness

Avoid sending raw measurements to AI merely to calculate statistics.

---

# 29. AI Analysis

AI analysis is explicit and user-initiated.

Example:

```text
Analyze

[ Last 7 Days ]
[ Last 30 Days ]
[ Since Last Appointment ]
[ Choose Dates ]

Focus

Overall Health
Mental Health / Mood
Physical Symptoms
Sleep
Cognitive Symptoms
Medication Changes
Something Specific
```

---

# 30. AI Privacy Preview

Before transmitting any data, show exactly what is going to be shared.

Example:

```text
Information to be analyzed

✓ Daily check-in summaries
✓ Symptom summaries
✓ Mood trends
✓ Sleep summaries
✓ Activity summaries
✓ Medication events
✓ Significant events

□ Journal text

Raw Apple Health samples:
NOT INCLUDED

[ Continue ]
```

Journal text should be separately opt-in.

For version 1, always preview data before sending.

---

# 31. Minimize AI Data Exposure

AI should usually receive summarized structured data rather than thousands of raw HealthKit samples.

Example:

```text
PERIOD
Aug 12 – Sep 11

DATA COMPLETENESS
Daily check-ins: 27/31
Sleep: 31/31
Mood: 26/31

MOOD
Average: 3.1/5
Previous period: 2.7/5

SLEEP
Average: 6h34m
Median: 6h41m
Under 6h: 8 nights

HEADACHE
18 days
11 moderate/severe
Average duration: 4h12m

ASSOCIATIONS CALCULATED LOCALLY
Headache severity vs sleep:
<6h = 2.3
6–7h = 1.8
7+h = 1.2
n = 24
```

---

# 32. AI Responsibilities

AI may:

- summarize the available data
- describe notable changes
- compare periods
- identify possible patterns
- identify information that may be worth discussing with a clinician
- help formulate questions
- answer questions about the user's own records

Examples:

- Has my sleep been improving?
- Do headaches appear related to sleep?
- How has my mood changed?
- What changed after a medication dose change?
- Which symptoms have improved?
- What should I mention at my PCP appointment?

---

# 33. AI Guardrails

The AI instructions must explicitly require:

- Distinguish recorded facts from interpretation.
- Never claim that correlation proves causation.
- Report uncertainty.
- Include sample size when useful.
- Mention missing or sparse data.
- Never treat missing data as normal.
- Avoid diagnosis from logs.
- Avoid independently recommending medication changes.
- Do not exaggerate tiny changes.
- Preserve meaningful worsening trends.
- Distinguish Apple Health data from user-entered observations.
- Quote journal text only when the user permitted journal sharing.
- Encourage appropriate clinician discussion when something appears worth reviewing.

The AI must never present itself as replacing a clinician.

---

# 34. Reports

Provide:

1. Psychiatry Report
2. Primary Care Report
3. Complete Report

Standard periods:

- Since Last Appointment
- Last 30 Days
- Last 90 Days
- Custom

Allow separate stored "last appointment" dates for psychiatry and PCP.

---

# 35. Psychiatry Report

Normal target length:

**1–2 pages**

Emphasize:

- mood
- anxiety
- irritability
- motivation
- energy
- sleep
- cognitive symptoms
- mental effort tolerance
- functioning
- medication events
- significant contextual changes

First section should provide an at-a-glance summary.

Example:

```text
PSYCHIATRY HEALTH SUMMARY
Aug 12 – Sep 11

DATA COVERAGE
Daily check-ins: 27/31
Mood entries:    27/31
Sleep data:      30/31

OVERVIEW
Mood             3.2/5
Previous period  2.8/5

Anxiety          Mild–Moderate
Energy           Low–Moderate
Sleep            6h34m average

FUNCTIONING

None / Little    11 days
Moderate          9 days
A Lot             7 days
```

---

# 36. PCP Report

Normal target length:

**1–2 pages**

Emphasize:

- physical symptoms
- cognitive symptoms
- symptom frequency
- symptom severity
- functioning
- sleep
- activity
- Apple Health summary statistics
- medication changes
- significant events

Example:

```text
PRIMARY CARE HEALTH SUMMARY
Aug 12 – Sep 11

MOST FREQUENT SYMPTOMS

Headache                 18 days
Fatigue                  16 days
Concentration problems   14 days
Memory problems          11 days
Light sensitivity         9 days

FUNCTIONAL IMPACT

Moderate or greater      16 days

SLEEP

Average                  6h34m
Range                    4h48m – 8h12m
```

Do not dump thousands of Apple Health readings into the report.

Summarize them.

---

# 37. Complete Report

Combine psychiatry and PCP information.

Normal target:

**2–4 pages**

Optional appendix may contain additional detail.

Do not create an enormous default report.

---

# 38. AI-Generated Report Narrative

AI may create a short narrative based on deterministic local statistics.

Label it clearly:

> AI-generated summary of recorded data

AI narrative must remain editable/removable before export.

Reports must also be generatable without AI.

---

# 39. Patient-Marked Observations

Any relevant entry should support:

> ⭐ Include in Next Report

Example:

```text
Aug 19

Had to stop working after about 40 minutes
because concentrating made my headache and
light sensitivity significantly worse.
```

This allows the user to identify observations they consider particularly important.

---

# 40. Report Preview

Before sharing:

```text
Report Preview

✓ Summary
✓ Mood
✓ Symptoms
✓ Sleep
✓ Functioning
✓ Medication Events
✓ Apple Health
✓ Patient-Marked Observations

□ Journal Excerpts
□ Significant Life Events
□ Detailed Appendix

[ Edit Narrative ]
[ Export PDF ]
```

The user controls what leaves the device.

---

# 41. Report Sharing

Generate PDF locally.

Use the standard iOS Share Sheet.

Examples:

- AirDrop
- Save to Files
- Print
- Mail
- Messages

No proprietary report-upload service is required.

Generated PDFs do not have to remain permanently stored in the app.

They can always be regenerated from the underlying data.

---

# 42. Local Database

Use an appropriate local persistent store such as SQLite or a native Apple persistence framework suitable for durable structured data.

The data model must support:

- Daily Check-Ins
- Mood measurements
- Symptoms
- Symptom Episodes
- Symptom Severity Changes
- Custom Symptoms
- Journal Entries
- Medications
- Medication Dose History
- Medication Events
- Context Events
- Life Events
- Functional Measurements
- Historical Imports
- Patient-Marked Observations
- Settings
- AI Analysis metadata where useful

The exact persistence implementation may be determined during architecture planning.

---

# 43. Database Safety

Once real user data exists:

**Destructive database resets are unacceptable.**

Schema updates must use migrations.

Example:

Version 1:

```text
symptom
severity
timestamp
note
```

Later version:

```text
symptom
severity
timestamp
note
duration
trigger
body_location
```

The application must migrate existing records.

It must never recreate the database merely because the schema changed.

---

# 44. Backup

The working database remains local.

Support encrypted backups.

Preferred personal-use destination:

**iCloud Drive**

The application must still function without iCloud.

Settings should show:

```text
BACKUP

Automatic Backup      ON

Last successful backup
Sep 11, 2026 — 8:14 AM

[ Back Up Now ]

[ Restore Backup ]
```

Backup failure should be visible.

Do not silently imply that a backup succeeded.

---

# 45. Portable Export

Provide:

> Export All Data

Create a portable package such as:

```text
HealthJournal-2026-09-11.zip

README.txt

data/
    checkins.csv
    symptoms.csv
    symptom-events.csv
    medications.csv
    medication-events.csv
    life-events.csv
    journal.csv

json/
    complete-export.json
```

CSV provides long-term human portability.

JSON preserves complete application structure.

The export format should be documented sufficiently that future software can understand it.

---

# 46. Restore / Import

Support restoring from:

- application backup
- complete data export when practical

Restoration must preserve:

- historical timestamps
- symptom episode relationships
- medication history
- original imported notes
- custom symptoms
- report markers

---

# 47. Apple Health and Backup Separation

The application's backup contains application-owned data.

Do not attempt to back up all of Apple Health.

HealthKit remains responsible for Apple Health records.

Data previously written from the app to Apple Health may continue to exist there independently of the app database.

---

# 48. Security

Use normal iOS application file protection.

Optional setting:

> Require Face ID to Open App

Default:

Off

Never put unnecessary friction in the logging workflow unless the user chooses it.

---

# 49. Logging and Sensitive Information

Production and debugging code must not print sensitive health information.

Never log:

- symptom notes
- journal entries
- HealthKit values
- medication details
- AI prompts containing health data
- generated reports

Do not leave sensitive debug dumps in application logs.

---

# 50. Delete Individual Records

Users must be able to delete individual:

- check-ins
- symptom events
- journal entries
- life events
- medication events

Appropriate confirmation should be used for destructive actions.

---

# 51. Delete All App Data

Provide:

> Delete All App Data

Require deliberate confirmation.

Clearly explain:

Deleting the application database does **not automatically delete records previously written to Apple Health**.

---

# 52. AI Settings

Example:

```text
AI ANALYSIS

AI Analysis                    ON

Allowed by default

✓ Structured symptom summaries
✓ Mood summaries
✓ Sleep summaries
✓ Activity summaries
✓ Medication events
✓ Significant events

Journal text
ASK EACH TIME

Raw Apple Health samples
NEVER

Preview before sending
ALWAYS
```

For the initial version, preview-before-send should not be disableable.

---

# 53. Onboarding

Initial setup should be brief.

Possible sequence:

1. Welcome
2. Explain local-first privacy
3. Configure favorite symptoms
4. Optional Apple Health connection
5. Optional medication list
6. Ask whether historical symptom/mood logs already exist

Example:

```text
Do you already have symptom or mood logs?

You can import them now or later.

[ Import Logs ]

[ Not Now ]
```

Avoid requiring all setup before the user can begin logging.

---

# 54. Accessibility and Low-Cognitive-Load Design

This is a major product requirement.

Prefer:

- large tap targets
- clear labels
- consistent scales
- limited choices per screen
- minimal typing
- simple navigation
- save-and-return behavior
- unfinished draft preservation
- voice dictation
- remembered frequent symptoms
- straightforward language

Avoid:

- deeply nested navigation
- excessive settings on entry screens
- dense dashboards
- unnecessary animations
- tiny chart labels
- color-only meaning

The app should remain usable on days when concentration and mental stamina are reduced.

---

# 55. What Version 1 Should NOT Become

Do not turn the first version into:

- a social network
- a clinician portal
- a cloud health platform
- a multi-user system
- a medication prescribing system
- a medication reminder platform
- an emergency diagnostic system
- an App Store product
- a cross-platform app
- a web application
- a remote medical-record repository

Keep it personal and focused.

---

# 56. Recommended Development Philosophy

Do not attempt to build the whole application in one pass.

Codex should work through small, testable milestones.

Each milestone should:

1. implement one coherent capability
2. compile
3. run on simulator/device where appropriate
4. be manually tested
5. preserve previous functionality
6. be committed or otherwise checkpointed before proceeding

Avoid giant rewrites.

---

# 57. Suggested High-Level Implementation Order

This is not yet the detailed Codex execution plan, but the likely sequence is:

## Phase 1 — Application Foundation

- Create SwiftUI project
- Basic navigation
- Local persistence
- Home screen

## Phase 2 — Daily Check-In

- Mood fields
- symptom favorites
- functioning
- notes
- backdated entries
- persistence

## Phase 3 — Symptom Episodes

- Log Symptom
- severity
- ongoing episodes
- severity changes
- end timestamps
- custom symptoms

## Phase 4 — Events and Medication History

- medication list
- dose history
- medication events
- context events
- life events

## Phase 5 — Timeline / History

- unified chronological view
- editing
- deletion
- filtering

## Phase 6 — Historical Import

- manual historical entry
- paste existing logs
- preservation of original text
- optional AI-assisted extraction
- mandatory review before save

## Phase 7 — Local Trends

- common date ranges
- symptom frequencies
- mood trends
- functioning trends
- comparisons
- local statistical calculations

## Phase 8 — HealthKit

- permission framework
- read selected metrics
- data-source visibility
- optional compatible symptom writing
- optional State of Mind integration

## Phase 9 — Reports Without AI

- Psychiatry Report
- PCP Report
- Complete Report
- report preview
- PDF generation
- iOS sharing

## Phase 10 — AI Integration

- minimized structured prompts
- preview before sending
- summaries
- questions about data
- report narrative
- guardrails

## Phase 11 — Backup / Restore / Export

- iCloud backup
- manual backup
- restore
- CSV export
- JSON export
- migration safety

## Phase 12 — Security / Polish

- optional Face ID
- accessibility improvements
- low-cognitive-load usability review
- error handling
- privacy review
- final testing

---

# 58. Definition of Success

The project is successful when the user can:

1. Open the app and record how they are doing with very little effort.
2. Record symptoms as they happen.
3. Change symptom severity over time.
4. Record meaningful medication and life events.
5. Enter historical observations.
6. Import previous Notes logs while preserving the original text.
7. View a chronological health timeline.
8. See understandable local trends.
9. Compare symptoms with relevant Apple Health measurements.
10. Ask AI questions about summarized data only when desired.
11. Generate concise reports tailored to psychiatry or primary care.
12. Review exactly what is included before sharing.
13. Export reports as PDFs.
14. Back up and restore the personal database safely.
15. Export the complete history into portable formats.
16. Continue using all core logging and reporting features without AI.

---

# 59. Non-Negotiable Requirements

The following should be treated as architectural constraints:

- Local-first storage.
- HealthKit remains authoritative for Apple Health data.
- Core application works without AI.
- AI data transmission is explicit and previewed.
- Journal text is separately opt-in for AI.
- Raw Apple Health measurements are not routinely uploaded to AI.
- Historical entry is fully supported.
- Original imported notes are preserved.
- AI-extracted health observations require user confirmation.
- Database upgrades use migrations.
- No destructive resets after real data exists.
- Reports are editable/reviewable before sharing.
- Correlation must never be presented as causation.
- AI must not diagnose from the logs.
- No arbitrary overall health score.
- Privacy-sensitive data must not appear in debug logs.
- Daily use must remain simple enough for periods of reduced concentration.

---

# 60. Project Status

**Product design: complete enough to begin implementation planning.**

The next artifact should be a separate:

# Codex Implementation Plan

That plan should translate this specification into small sequential tasks, beginning with project creation and the minimal local data architecture.

Codex should not be asked to implement the entire specification in one request.