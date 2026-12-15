import Foundation
import SwiftData

enum HealthJournalSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        [DailyCheckIn.self]
    }

    @Model
    final class DailyCheckIn {
        @Attribute(.unique) var id: UUID
        var entryDate: Date
        var createdAt: Date
        var modifiedAt: Date
        var mood: Int?
        var anxiety: Int?
        var energy: Int?
        var irritability: Int?
        var overwhelmed: Int?
        var motivation: Int?
        var functionalImpact: Int?
        var mentalEffortTolerance: Int?
        var notes: String?

        init(entryDate: Date, notes: String? = nil) {
            let now = Date()

            id = UUID()
            self.entryDate = entryDate
            createdAt = now
            modifiedAt = now
            self.notes = notes
        }
    }
}

typealias DailyCheckIn = HealthJournalSchemaV1.DailyCheckIn

@Model
final class SymptomDefinition {
    @Attribute(.unique) var id: UUID
    var name: String
    var category: String
    var isBuiltIn: Bool
    var isFavorite: Bool
    var sortOrder: Int
    var healthKitMappingIdentifier: String?
    var isActive: Bool

    init(
        name: String,
        category: String,
        isBuiltIn: Bool,
        isFavorite: Bool = false,
        sortOrder: Int,
        healthKitMappingIdentifier: String? = nil,
        isActive: Bool = true
    ) {
        id = UUID()
        self.name = name
        self.category = category
        self.isBuiltIn = isBuiltIn
        self.isFavorite = isFavorite
        self.sortOrder = sortOrder
        self.healthKitMappingIdentifier = healthKitMappingIdentifier
        self.isActive = isActive
    }
}

enum HealthJournalSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)

    static var models: [any PersistentModel.Type] {
        [HealthJournalSchemaV1.DailyCheckIn.self, SymptomDefinition.self]
    }
}

@Model
final class DailySymptomObservation {
    @Attribute(.unique) var id: UUID
    var checkInID: UUID
    var symptomDefinitionID: UUID
    var severity: Int
    var createdAt: Date
    var modifiedAt: Date

    init(checkInID: UUID, symptomDefinitionID: UUID, severity: Int) {
        let now = Date()

        id = UUID()
        self.checkInID = checkInID
        self.symptomDefinitionID = symptomDefinitionID
        self.severity = severity
        createdAt = now
        modifiedAt = now
    }
}

enum HealthJournalSchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            HealthJournalSchemaV1.DailyCheckIn.self,
            SymptomDefinition.self,
            DailySymptomObservation.self
        ]
    }
}

@Model
final class SymptomEpisode {
    @Attribute(.unique) var id: UUID
    var symptomDefinitionID: UUID
    var startDate: Date
    var endDate: Date?
    var createdAt: Date
    var modifiedAt: Date
    var notes: String?
    var patientMarkedForReport: Bool

    init(
        symptomDefinitionID: UUID,
        startDate: Date,
        endDate: Date? = nil,
        notes: String? = nil
    ) {
        let now = Date()

        id = UUID()
        self.symptomDefinitionID = symptomDefinitionID
        self.startDate = startDate
        self.endDate = endDate
        createdAt = now
        modifiedAt = now
        self.notes = notes
        patientMarkedForReport = false
    }
}

@Model
final class SymptomChange {
    @Attribute(.unique) var id: UUID
    var episodeID: UUID
    var timestamp: Date
    var severity: Int
    var note: String?

    init(episodeID: UUID, timestamp: Date, severity: Int, note: String? = nil) {
        id = UUID()
        self.episodeID = episodeID
        self.timestamp = timestamp
        self.severity = severity
        self.note = note
    }
}

enum HealthJournalSchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            HealthJournalSchemaV1.DailyCheckIn.self,
            SymptomDefinition.self,
            DailySymptomObservation.self,
            SymptomEpisode.self,
            SymptomChange.self
        ]
    }
}

@Model
final class Medication {
    @Attribute(.unique) var id: UUID
    var name: String
    var notes: String?
    var isActive: Bool
    var createdAt: Date
    var modifiedAt: Date

    init(name: String, notes: String? = nil, isActive: Bool = true) {
        let now = Date()

        id = UUID()
        self.name = name
        self.notes = notes
        self.isActive = isActive
        createdAt = now
        modifiedAt = now
    }
}

@Model
final class MedicationDosePeriod {
    @Attribute(.unique) var id: UUID
    var medicationID: UUID
    var doseText: String
    var frequencyText: String
    var startDate: Date
    var endDate: Date?
    var createdAt: Date
    var modifiedAt: Date

    init(
        medicationID: UUID,
        doseText: String,
        frequencyText: String,
        startDate: Date,
        endDate: Date? = nil
    ) {
        let now = Date()

        id = UUID()
        self.medicationID = medicationID
        self.doseText = doseText
        self.frequencyText = frequencyText
        self.startDate = startDate
        self.endDate = endDate
        createdAt = now
        modifiedAt = now
    }
}

@Model
final class MedicationEvent {
    @Attribute(.unique) var id: UUID
    var medicationID: UUID
    var eventType: String
    var timestamp: Date
    var notes: String?
    var createdAt: Date

    init(
        medicationID: UUID,
        eventType: String,
        timestamp: Date,
        notes: String? = nil
    ) {
        id = UUID()
        self.medicationID = medicationID
        self.eventType = eventType
        self.timestamp = timestamp
        self.notes = notes
        createdAt = Date()
    }
}

enum HealthJournalSchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            HealthJournalSchemaV1.DailyCheckIn.self,
            SymptomDefinition.self,
            DailySymptomObservation.self,
            SymptomEpisode.self,
            SymptomChange.self,
            Medication.self,
            MedicationDosePeriod.self,
            MedicationEvent.self
        ]
    }
}

@Model
final class JournalEvent {
    @Attribute(.unique) var id: UUID
    var timestamp: Date
    var category: String
    var impact: Int?
    var notes: String?
    var patientMarkedForReport: Bool
    var createdAt: Date
    var modifiedAt: Date

    init(
        timestamp: Date,
        category: String,
        impact: Int? = nil,
        notes: String? = nil,
        patientMarkedForReport: Bool = false
    ) {
        let now = Date()

        id = UUID()
        self.timestamp = timestamp
        self.category = category
        self.impact = impact
        self.notes = notes
        self.patientMarkedForReport = patientMarkedForReport
        createdAt = now
        modifiedAt = now
    }
}

enum HealthJournalSchemaV6: VersionedSchema {
    static let versionIdentifier = Schema.Version(6, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            HealthJournalSchemaV1.DailyCheckIn.self,
            SymptomDefinition.self,
            DailySymptomObservation.self,
            SymptomEpisode.self,
            SymptomChange.self,
            Medication.self,
            MedicationDosePeriod.self,
            MedicationEvent.self,
            JournalEvent.self
        ]
    }
}

@Model
final class PatientReportMarker {
    @Attribute(.unique) var id: UUID
    var recordType: String
    var recordID: UUID
    var createdAt: Date

    init(recordType: String, recordID: UUID) {
        id = UUID()
        self.recordType = recordType
        self.recordID = recordID
        createdAt = .now
    }
}

enum HealthJournalSchemaV7: VersionedSchema {
    static let versionIdentifier = Schema.Version(7, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            HealthJournalSchemaV1.DailyCheckIn.self,
            SymptomDefinition.self,
            DailySymptomObservation.self,
            SymptomEpisode.self,
            SymptomChange.self,
            Medication.self,
            MedicationDosePeriod.self,
            MedicationEvent.self,
            JournalEvent.self,
            PatientReportMarker.self
        ]
    }
}

enum HealthJournalMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [
            HealthJournalSchemaV1.self,
            HealthJournalSchemaV2.self,
            HealthJournalSchemaV3.self,
            HealthJournalSchemaV4.self,
            HealthJournalSchemaV5.self,
            HealthJournalSchemaV6.self,
            HealthJournalSchemaV7.self
        ]
    }

    static var stages: [MigrationStage] {
        [
            .lightweight(
                fromVersion: HealthJournalSchemaV1.self,
                toVersion: HealthJournalSchemaV2.self
            ),
            .lightweight(
                fromVersion: HealthJournalSchemaV2.self,
                toVersion: HealthJournalSchemaV3.self
            ),
            .lightweight(
                fromVersion: HealthJournalSchemaV3.self,
                toVersion: HealthJournalSchemaV4.self
            ),
            .lightweight(
                fromVersion: HealthJournalSchemaV4.self,
                toVersion: HealthJournalSchemaV5.self
            ),
            .lightweight(
                fromVersion: HealthJournalSchemaV5.self,
                toVersion: HealthJournalSchemaV6.self
            ),
            .lightweight(
                fromVersion: HealthJournalSchemaV6.self,
                toVersion: HealthJournalSchemaV7.self
            )
        ]
    }
}

// Each released schema remains unchanged. Future schema versions will be added
// to HealthJournalMigrationPlan with an explicit migration stage so existing
// journals are upgraded rather than erased and recreated.

extension SymptomEpisode {
    func initialRating(in changes: [SymptomChange]) -> SymptomChange? {
        let matches = changes.filter { $0.episodeID == id && $0.timestamp == startDate }
        // Older updates can share a timestamp. Use a stable tie-breaker across screens.
        return matches.min { lhs, rhs in
            if (lhs.note == nil) != (rhs.note == nil) { return lhs.note == nil }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

enum DataIntegrityRules {
    static func rangesOverlap(
        start: Date,
        end: Date?,
        otherStart: Date,
        otherEnd: Date?
    ) -> Bool {
        start < (otherEnd ?? .distantFuture) && otherStart < (end ?? .distantFuture)
    }

    // Dose pickers show calendar days, but older records can include a time of day.
    static func automaticDoseEnd(
        for period: MedicationDosePeriod,
        before change: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date? {
        let changeDay = calendar.startOfDay(for: change)
        guard period.endDate == nil, period.startDate < changeDay,
              let previousDay = calendar.date(byAdding: .day, value: -1, to: changeDay) else {
            return nil
        }
        return max(period.startDate, previousDay)
    }

    static func hasOverlappingDosePeriod(
        medicationID: UUID,
        start: Date,
        end: Date?,
        excludingID: UUID? = nil,
        periods: [MedicationDosePeriod]
    ) -> Bool {
        periods.contains {
            $0.id != excludingID && $0.medicationID == medicationID
                && rangesOverlap(start: start, end: end, otherStart: $0.startDate, otherEnd: $0.endDate)
        }
    }
}
