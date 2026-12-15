# Contributor guidance

Use a fresh simulator and synthetic records when testing. Keep tests independent of HealthKit permissions, AI providers, and real sharing. Preserve iOS file protection and distinguish app-owned temporary sharing copies from saved files and encrypted backups.

Use SymptomEntryPersistence.create for symptom logs. The existing startDate holds the observation timestamp. A missing endDate never implies ongoing symptoms. Preserve legacy end dates and updates, and keep medication range validation separate.

Keep original historical notes distinct from life events when editing JournalEvent records. The standalone Life Events report and its PDF use the same filtered list without an event limit.
