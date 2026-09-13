# Personal Health Journal — Implementation Plan Update After Phase 46

This document is an addendum to the existing implementation plan. The app has already been implemented through Phase 46 and has begun being used with real data.

Do not redesign or rewrite working portions of the application unnecessarily. First inspect the existing architecture and implementation, then integrate these changes incrementally while preserving existing functionality, stored data, HealthKit integration, security/privacy behavior, and UI behavior that is already working.

The priorities in this update are:

1. Adopt a local-first AI architecture using Apple Foundation Models, Private Cloud Compute, and the existing ChatGPT integration.
2. Improve the readability and visual organization of AI-generated information.
3. Improve Password AutoFill support in Settings.
4. Preserve compatibility with the existing app and existing user data.

---

# Phase 47 — AI Architecture Refactor

## Goal

Change the AI architecture from primarily relying on ChatGPT to a tiered system:

**Local Apple Foundation Model → Private Cloud Compute → ChatGPT**

The application's own journal/database and HealthKit data remain the authoritative source of health information.

AI models should analyze retrieved data. They should not become the authoritative storage mechanism for health information.

## Architecture principles

### Tier 1 — On-device Apple Foundation Model

Prefer Apple's on-device Foundation Model whenever the requested task can reasonably be completed locally.

Candidate tasks include:

- Extracting structured information from journal entries.
- Identifying symptoms mentioned in free-form text.
- Extracting symptom severity when explicitly stated.
- Mood classification or extraction.
- Tagging and categorization.
- Summarizing individual entries.
- Summarizing relatively small collections of entries.
- Semantic search and retrieval.
- Identifying relevant journal entries before performing more expensive analysis.
- Preparing structured context for another AI model.

Whenever possible, raw personal data should remain on the device.

Do not assume that every task listed above must immediately be converted to the local model. Inspect the existing implementation first and migrate appropriate functionality incrementally.

### Tier 2 — Apple Private Cloud Compute

Use Apple's `PrivateCloudComputeLanguageModel` for tasks that exceed the practical capabilities or context limits of the on-device model but do not require ChatGPT.

Candidate tasks include:

- Longer-period summaries.
- Analysis involving larger collections of journal entries.
- More complex reasoning across journal information.
- Larger HealthKit + journal contexts.
- Multi-step analysis.
- Questions in "Ask About My Data" that can be answered effectively by Apple's PCC model.

Use the Foundation Models framework so that on-device and PCC implementations share as much infrastructure as practical.

PCC availability must never be assumed.

Check availability at runtime and handle:

- unsupported devices;
- Apple Intelligence being unavailable or disabled;
- no network connectivity;
- PCC usage limits;
- temporary PCC failures;
- other Foundation Models errors.

Failure of PCC must not cause data loss or make the rest of the journal unusable.

### Tier 3 — ChatGPT

Retain the existing ChatGPT integration.

ChatGPT should become the optional high-capability reasoning tier rather than automatically receiving every AI request.

Good candidates include:

- complex longitudinal analysis;
- difficult correlation questions;
- comprehensive reports;
- questions where the Apple models produce insufficient results;
- tasks where the user explicitly requests deeper AI analysis.

Before sending information to ChatGPT, retrieve and prepare only the information reasonably necessary for the requested analysis.

Do not automatically send the entire journal or entire HealthKit history when a smaller relevant dataset will answer the question.

Preserve the existing privacy/security handling of the ChatGPT API credential.

## Model-routing layer

Create or refactor toward a clean AI abstraction rather than scattering model-selection decisions throughout SwiftUI views.

The UI should request an operation such as:

- summarize;
- extract;
- search;
- analyze;
- answer question;

and the AI/service layer should determine which available model is appropriate.

Where practical, use Apple's current Foundation Models `LanguageModel` abstraction so that model implementations can be changed without rewriting the higher-level analysis pipeline.

The routing policy should consider:

- task complexity;
- context size;
- privacy;
- model availability;
- network availability;
- PCC usage availability;
- whether ChatGPT is configured;
- whether the user explicitly requests a particular analysis level.

Do not silently send data to ChatGPT merely because a local/PCC operation failed.

If escalation would move data from Apple's local/PCC environment to ChatGPT, respect the application's existing privacy choices and make that boundary clear.

## Graceful degradation

The app must continue to function as a health journal without any AI provider.

Expected capability progression should be approximately:

**Journal/HealthKit only**

→ on-device Apple AI available

→ PCC available

→ ChatGPT configured

Each additional capability enhances the application rather than becoming a dependency for basic operation.

## Local semantic retrieval

Investigate using Apple's current local semantic-search capabilities or another appropriate local implementation to improve "Ask About My Data."

The goal is to retrieve information based on meaning rather than requiring literal keyword matches.

Example questions:

- "When did I mention having trouble remembering words?"
- "Show me times when activity seemed to make me feel worse."
- "When did I start reporting that headaches were improving?"
- "What symptoms have I mentioned after poor sleep?"

Prefer local retrieval of relevant records before giving context to an LLM.

Do not allow the LLM to invent journal events that are not supported by retrieved application data.

---

# Phase 48 — AI Analysis Readability Redesign

## Problem observed during real-world use

The current AI Analysis output contains useful information, but the presentation is visually crowded and difficult to read and decipher.

This affects both:

- **AI Analysis**
- **Ask About My Data responses**

The goal is not merely to increase spacing. The information needs a clearer visual hierarchy.

## Requirements

Replace large, dense blocks of AI-generated text with structured presentation wherever possible.

Use native SwiftUI presentation patterns and preserve accessibility/Dynamic Type support.

### Suggested hierarchy

An analysis should be capable of displaying sections such as:

**Summary**

A short, easily readable overview.

**Key Findings**

Separate important findings into visually distinct items.

**Symptoms / Mood / Trends**

Present relevant categories separately rather than embedding everything in one paragraph.

**Possible Patterns**

Clearly separate observed patterns from raw facts.

**Data Used**

When useful, provide a concise indication of the period and sources included in the analysis.

Examples:

- Journal: Sep 1–13
- Sleep: Apple Health
- Activity: Apple Health
- 11 journal entries analyzed

Do not expose implementation details or token counts here.

### Progressive disclosure

Avoid presenting every detail at once.

Use expandable/collapsible sections where appropriate so the initial screen emphasizes the most important information.

For example:

Summary

Key Findings

▶ Symptoms

▶ Mood

▶ Sleep

▶ Activity

▶ Supporting Details

The exact UI should fit the application's existing design language. Do not blindly implement this example if another native design fits the existing interface better.

### Readability

Review:

- font sizes;
- line spacing;
- paragraph spacing;
- section spacing;
- margins/padding;
- maximum readable text width where relevant;
- headings;
- bullets;
- cards/grouped sections;
- contrast;
- separation between the user's question and the AI response.

Avoid excessive visual decoration.

The result should feel calm, clean, and easy to scan rather than dashboard-like or information-dense.

### Structured AI output

Where appropriate, modify prompts and model responses so the AI produces structured data rather than asking SwiftUI to interpret arbitrary prose.

Prefer typed Swift structures using Foundation Models guided generation (`@Generable`) where appropriate.

For example, an analysis result might conceptually contain:

- summary;
- key findings;
- trends;
- symptoms;
- mood observations;
- supporting evidence;
- limitations/caveats.

Do not force every AI response into the same schema if the question doesn't justify it.

"Ask About My Data" should still feel conversational.

### Distinguish data from interpretation

The UI should visually distinguish:

**Observed/retrieved information**

from

**AI interpretation**

where doing so is useful.

Avoid wording or presentation that makes an AI-generated hypothesis look like a medical fact.

Preserve any existing safety language regarding medical interpretation.

---

# Phase 49 — Password Manager AutoFill

## Problem observed during real-world use

In Settings, selecting a password from the password manager currently appears to offer only **Copy Password**.

The password then has to be manually pasted into the password field.

## Goal

Allow normal iOS Password AutoFill behavior so a credential selected from the user's configured password manager can populate the field directly when iOS supports it.

## Investigation

First inspect the existing Settings password/API-key input implementation.

Determine whether it uses:

- `SecureField`;
- `TextField`;
- a custom SwiftUI control;
- UIKit wrapping;
- custom focus/input handling.

Avoid replacing the existing credential storage mechanism unless necessary.

## Implementation

For an existing password credential field, correctly identify the field to iOS as password content using the appropriate content type, such as:

`.textContentType(.password)`

Do **not** use `.newPassword` unless the field actually represents creation of a new credential.

Make sure custom input behavior is not preventing the standard system keyboard and Password AutoFill UI from operating.

If there is an associated username/account field, identify it appropriately as `.username` where applicable.

If the credential being stored is actually an API key rather than a conventional website username/password credential, investigate what Password AutoFill behavior iOS legitimately supports before forcing password semantics onto a field where they do not apply.

Do not weaken secure storage or expose the credential merely to gain AutoFill functionality.

The credential should continue to be stored securely using the existing Keychain-based mechanism if that is what the app currently uses.

## Acceptance test

With a third-party password manager configured as an iOS AutoFill provider:

1. Open Settings.
2. Focus the credential/password field.
3. Invoke Password AutoFill.
4. Select the saved credential.
5. Where supported by iOS and the password manager, the password should populate the field directly without requiring Copy → Paste.
6. Saving Settings should continue to work normally.
7. Relaunching the application should preserve the existing secure credential behavior.

Test Apple's Passwords app as well as a third-party password manager if practical.

---

# Phase 50 — AI Routing, Privacy, and Failure Testing

Add focused tests for the new AI architecture.

Test at minimum:

- on-device model available;
- on-device model unavailable;
- PCC available;
- PCC unavailable;
- PCC usage limit reached;
- offline operation;
- ChatGPT configured;
- ChatGPT not configured;
- ChatGPT request failure;
- model returning malformed or incomplete structured output;
- large journal histories;
- no relevant journal records;
- HealthKit permission partially granted;
- HealthKit permission denied.

Verify that an AI failure never corrupts journal or HealthKit-derived data.

Verify that model routing does not accidentally send information to a different provider than intended.

Where practical, log the selected AI tier for debugging without logging private health/journal contents.

---

# Phase 51 — Migration and Regression Review

Before considering this architecture change complete:

1. Verify all existing data remains readable.
2. Do not perform a destructive database migration.
3. Verify journal creation/editing/deletion still works.
4. Verify existing HealthKit integration.
5. Verify existing AI Analysis behavior using the new presentation.
6. Verify Ask About My Data.
7. Verify Settings and secure credential storage.
8. Verify application launch with no network.
9. Verify application launch with Apple Intelligence unavailable.
10. Verify existing functionality implemented through Phase 46 has not regressed.

Do not remove the existing ChatGPT implementation until the replacement/routing architecture has been tested against it.

---

# Implementation Approach for Codex

Do **not** attempt Phases 47–51 as one large rewrite.

Start by inspecting the current codebase and existing implementation plan through Phase 46.

Then:

1. Report how AI Analysis, Ask About My Data, model/API access, credential storage, and the Settings password field are currently implemented.
2. Identify the smallest architectural changes necessary to support the new model-routing design.
3. Update the existing implementation plan with Phases 47–51.
4. Implement one phase at a time.
5. Build and test after each meaningful change.
6. Preserve working functionality instead of rewriting unrelated code.
7. Stop and report any Apple API, entitlement, deployment-target, signing, or developer-account requirement that prevents a planned feature rather than working around it in an insecure way.

Because this is a personal health journal containing sensitive information, prefer local processing and data minimization throughout the implementation.