# Contributor guidance

Use a fresh simulator and synthetic records when testing. Keep tests independent of HealthKit permissions, AI providers, and real sharing. Preserve iOS file protection and distinguish app-owned temporary sharing copies from saved files and encrypted backups.

Use SymptomEntryPersistence.create for symptom logs. The existing startDate holds the observation timestamp. A missing endDate never implies ongoing symptoms. Preserve legacy end dates and updates, and keep medication range validation separate.

Keep original historical notes distinct from life events when editing JournalEvent records. The standalone Life Events report and its PDF use the same filtered list without an event limit.

Keep the Symptom Report preview and PDF on the same chronological entries. Preserve separate legacy changes. Daily ratings use the check-in day and exclude severity zero and general check-in notes.

Use SleepHistory for all sleep summaries. Convert the requested calendar range to local 6 p.m. boundaries once, merge overlapping asleep stages, and count only days with sleep. Keep snapshot dates equal to the requested journal dates. Apply HealthKit history limits per type and per period. Never infer permission from a missing cutoff or treat missing days as zero.

Weekly Insights uses the seven completed local days before today. Preserve Symptom Report entry semantics, count distinct days separately from ratings and include only explicit medication change events. Show Apple Health comparisons only for the same metric across two unrestricted, fully recorded weeks. Keep the card local and read-only.

Request each expanded HealthKit measurement separately for reading only. Keep manual assessments under reserved ManualAssessmentKind categories. Exclude them from life events, reports and AI excerpts. Preserve them in History and separate portable CSV output. Use backup schema 3 for journals with appointment questions, schema 2 for journals with assessments but no questions, and schema 1 otherwise.

Comparisons use one outcome per local date. Preserve explicit zero check-in ratings, peak symptom severity, and dated legacy updates. Only pair observed Health values on completed days. Use SleepHistory with the noon cutoff only for prior-night comparisons. Other sleep summaries use the full evening-to-evening window. Keep assessments and original historical notes out of life-event comparisons.

Recovery and Function compares adjacent completed calendar periods. Keep each measure separate, use daily peak symptom ratings and full evening-to-evening sleep, and preserve each period’s Health availability. Only show differences between averages when every day in both periods is recorded and neither period is restricted.

Appointment Preparation includes the selected visit day through today. Keep saved questions separate from life events, other reports and AI excerpts. Questions remain selectable across visit dates. Use the same immutable selected ReportPDFDocument for review and PDF generation. Respect existing file protection and temporary sharing cleanup.

Ask About My Data uses JournalQuestionParser and JournalAnswer for supported English questions. Keep local evidence separate from provider payloads. Never cap structured date searches at the semantic excerpt limit. Preserve explicit zero ratings for daily peak comparisons and exclude zero from symptom occurrences. Do not answer an ambiguous question with a different measure. Keep the privacy preview and approval tied to the exact request for all provider analysis.

Request only labResultRecord on the dedicated clinical read path. Never use HealthKit import dates as collection dates. Filter by the source calendar day and keep unrenderable ranges distinct from absent ones. Use synthetic FHIR fixtures. Keep clinical fields out of ReportData, AI, persistence and logs. Add only expressly selected LabResult.reportItem values at the protected PDF boundary and invalidate stale selections on range changes and backgrounding.

Use StatisticsDateRange.dayCount(calendar:) for calendar-day coverage, including zones where a daylight-saving change skips midnight. Use HealthKit daily cumulative statistics for activity averages, individual reading intervals for discrete series and a single blood pressure correlation for each paired reading. Validate dedicated record text and flags before restore.
