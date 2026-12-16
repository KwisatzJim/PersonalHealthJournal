import CryptoKit
import Foundation
import Security
import SwiftData

struct BackupMetadata: Codable, Equatable {
    let createdAt: Date
    let schemaVersion: Int
    let appVersion: String
    let recordCount: Int
}

struct HealthJournalBackup: Codable {
    static let format = "PersonalHealthJournalBackup"
    static let schemaVersion = 1

    // Older readers would treat assessments and questions as shareable life events.
    // Use the oldest compatible format for each journal.
    static func requiredVersion(for events: [JournalEventRecord]) -> Int {
        if events.contains(where: { AppointmentQuestion.matches($0.category) }) { return 3 }
        return events.contains { ManualAssessmentKind.matches($0.category) } ? 2 : schemaVersion
    }

    let format: String
    let metadata: BackupMetadata
    let checkIns: [CheckInRecord]
    let symptomDefinitions: [SymptomDefinitionRecord]
    let observations: [ObservationRecord]
    let episodes: [EpisodeRecord]
    let changes: [ChangeRecord]
    let medications: [MedicationRecord]
    let dosePeriods: [DosePeriodRecord]
    let medicationEvents: [MedicationEventRecord]
    let journalEvents: [JournalEventRecord]
    let reportMarkers: [ReportMarkerRecord]

    var calculatedRecordCount: Int {
        checkIns.count + symptomDefinitions.count + observations.count + episodes.count + changes.count
            + medications.count + dosePeriods.count + medicationEvents.count + journalEvents.count + reportMarkers.count
    }

    func validate() throws {
        guard format == Self.format, metadata.schemaVersion == Self.requiredVersion(for: journalEvents) else {
            throw BackupError.unsupportedFormat
        }
        guard metadata.recordCount == calculatedRecordCount else {
            throw BackupError.invalidContents("The backup says it contains \(metadata.recordCount) records, but \(calculatedRecordCount) were found.")
        }
        try requireUnique(checkIns.map(\.id), description: "Daily Check-In identifiers")
        try requireUnique(symptomDefinitions.map(\.id), description: "symptom identifiers")
        try requireUnique(observations.map(\.id), description: "daily symptom identifiers")
        try requireUnique(episodes.map(\.id), description: "symptom episode identifiers")
        try requireUnique(changes.map(\.id), description: "symptom change identifiers")
        try requireUnique(medications.map(\.id), description: "medication identifiers")
        try requireUnique(dosePeriods.map(\.id), description: "dose-period identifiers")
        try requireUnique(medicationEvents.map(\.id), description: "medication-event identifiers")
        try requireUnique(journalEvents.map(\.id), description: "life-event identifiers")
        try requireUnique(reportMarkers.map(\.id), description: "report-marker identifiers")
        try requireUnique(checkIns.map(\.entryDate), description: "Daily Check-In dates")
        try requireUnique(observations.map { "\($0.checkInID.uuidString)|\($0.symptomDefinitionID.uuidString)" },
            description: "Daily Check-In symptom selections")
        try requireUnique(reportMarkers.map { "\($0.recordType)|\($0.recordID.uuidString)" },
            description: "report selections")

        let checkInIDs = Set(checkIns.map(\.id))
        let symptomIDs = Set(symptomDefinitions.map(\.id))
        let episodeIDs = Set(episodes.map(\.id))
        let medicationIDs = Set(medications.map(\.id))
        guard observations.allSatisfy({ checkInIDs.contains($0.checkInID) && symptomIDs.contains($0.symptomDefinitionID) }) else {
            throw BackupError.invalidRelationships("A Daily Check-In symptom refers to a missing check-in or symptom.")
        }
        guard episodes.allSatisfy({ symptomIDs.contains($0.symptomDefinitionID) }) else {
            throw BackupError.invalidRelationships("A symptom episode refers to a missing symptom.")
        }
        guard changes.allSatisfy({ episodeIDs.contains($0.episodeID) }) else {
            throw BackupError.invalidRelationships("A severity change refers to a missing symptom episode.")
        }
        guard dosePeriods.allSatisfy({ medicationIDs.contains($0.medicationID) }),
              medicationEvents.allSatisfy({ medicationIDs.contains($0.medicationID) }) else {
            throw BackupError.invalidRelationships("A dose period or medication event refers to a missing medication.")
        }
        let markerTargets: [String: Set<UUID>] = [
            "dailyCheckIn": checkInIDs,
            "medicationEvent": Set(medicationEvents.map(\.id))
        ]
        guard reportMarkers.allSatisfy({ markerTargets[$0.recordType]?.contains($0.recordID) == true }) else {
            throw BackupError.invalidRelationships("A report selection refers to a record that no longer exists.")
        }

        for checkIn in checkIns {
            let day = checkIn.entryDate.formatted(date: .abbreviated, time: .omitted)
            let fields: [(String, Int?, ClosedRange<Int>)] = [
                ("Mood", checkIn.mood, 1...5), ("Anxiety", checkIn.anxiety, 0...3),
                ("Energy", checkIn.energy, 1...5), ("Irritability", checkIn.irritability, 0...3),
                ("Feeling Overwhelmed", checkIn.overwhelmed, 0...3),
                ("Motivation", checkIn.motivation, 1...5),
                ("Impact on Normal Activities", checkIn.functionalImpact, 0...4),
                ("Mental Effort Tolerance", checkIn.mentalEffortTolerance, 0...3)
            ]
            if let invalid = fields.first(where: { value in value.1.map { !value.2.contains($0) } ?? false }) {
                throw BackupError.invalidContents("Daily Check-In on \(day) has \(invalid.0) value \(invalid.1!), outside \(invalid.2.lowerBound)–\(invalid.2.upperBound).")
            }
        }
        if let observation = observations.first(where: { !(0...3).contains($0.severity) }) {
            throw BackupError.invalidContents("A Daily Check-In symptom has severity \(observation.severity), outside 0–3.")
        }
        if let change = changes.first(where: { !(1...3).contains($0.severity) }) {
            throw BackupError.invalidContents("A symptom episode change has severity \(change.severity), outside 1–3.")
        }
        if symptomDefinitions.contains(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw BackupError.invalidContents("A symptom has an empty name.")
        }
        if medications.contains(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw BackupError.invalidContents("A medication has an empty name.")
        }
        if let period = dosePeriods.first(where: { $0.doseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw BackupError.invalidContents("A medication dose beginning \(period.startDate.formatted(date: .abbreviated, time: .omitted)) has an empty dose.")
        }
        if let period = dosePeriods.first(where: { period in
            period.endDate.map { $0 < period.startDate } ?? false
        }) {
            throw BackupError.invalidContents("A medication dose ending \(period.endDate!.formatted(date: .abbreviated, time: .omitted)) ends before it begins.")
        }
        if let episode = episodes.first(where: { episode in
            episode.endDate.map { $0 < episode.startDate } ?? false
        }) {
            throw BackupError.invalidContents("A symptom episode ending \(episode.endDate!.formatted(date: .abbreviated, time: .omitted)) ends before it begins.")
        }
        for assessment in journalEvents where ManualAssessmentKind.matches(assessment.category) {
            guard let result = assessment.notes, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  assessment.impact == nil, !assessment.patientMarkedForReport else {
                throw BackupError.invalidContents("A manual assessment is missing its result or has invalid event fields.")
            }
        }
        for question in journalEvents where AppointmentQuestion.matches(question.category) {
            guard let text = question.notes, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  question.impact == nil, !question.patientMarkedForReport else {
                throw BackupError.invalidContents("An appointment question is missing text or has invalid event fields.")
            }
        }
        if let event = journalEvents.first(where: { $0.impact.map { !(1...3).contains($0) } ?? false }) {
            throw BackupError.invalidContents("A life event on \(event.timestamp.formatted(date: .abbreviated, time: .omitted)) has impact \(event.impact!), outside 1–3.")
        }

        for (index, period) in dosePeriods.enumerated() {
            guard !dosePeriods.dropFirst(index + 1).contains(where: {
                $0.medicationID == period.medicationID
                    && DataIntegrityRules.rangesOverlap(start: period.startDate, end: period.endDate,
                        otherStart: $0.startDate, otherEnd: $0.endDate)
            }) else {
                let name = medications.first { $0.id == period.medicationID }?.name ?? "Unknown medication"
                throw BackupError.invalidContents("\(name) has overlapping dose periods. Adjust one of those date ranges before backing up.")
            }
        }
    }

    private func requireUnique<Value: Hashable>(_ ids: [Value], description: String) throws {
        guard Set(ids).count == ids.count else { throw BackupError.duplicateIdentifiers(description) }
    }
}

struct CheckInRecord: Codable, Equatable {
    let id: UUID; let entryDate: Date; let createdAt: Date; let modifiedAt: Date
    let mood: Int?; let anxiety: Int?; let energy: Int?; let irritability: Int?
    let overwhelmed: Int?; let motivation: Int?; let functionalImpact: Int?
    let mentalEffortTolerance: Int?; let notes: String?
}
struct SymptomDefinitionRecord: Codable, Equatable {
    let id: UUID; let name: String; let category: String; let isBuiltIn: Bool; let isFavorite: Bool
    let sortOrder: Int; let healthKitMappingIdentifier: String?; let isActive: Bool
}
struct ObservationRecord: Codable, Equatable {
    let id: UUID; let checkInID: UUID; let symptomDefinitionID: UUID; let severity: Int
    let createdAt: Date; let modifiedAt: Date
}
struct EpisodeRecord: Codable, Equatable {
    let id: UUID; let symptomDefinitionID: UUID; let startDate: Date; let endDate: Date?
    let createdAt: Date; let modifiedAt: Date; let notes: String?; let patientMarkedForReport: Bool
}
struct ChangeRecord: Codable, Equatable {
    let id: UUID; let episodeID: UUID; let timestamp: Date; let severity: Int; let note: String?
}
struct MedicationRecord: Codable, Equatable {
    let id: UUID; let name: String; let notes: String?; let isActive: Bool; let createdAt: Date; let modifiedAt: Date
}
struct DosePeriodRecord: Codable, Equatable {
    let id: UUID; let medicationID: UUID; let doseText: String; let frequencyText: String
    let startDate: Date; let endDate: Date?; let createdAt: Date; let modifiedAt: Date
}
struct MedicationEventRecord: Codable, Equatable {
    let id: UUID; let medicationID: UUID; let eventType: String; let timestamp: Date; let notes: String?; let createdAt: Date
}
struct JournalEventRecord: Codable, Equatable {
    let id: UUID; let timestamp: Date; let category: String; let impact: Int?; let notes: String?
    let patientMarkedForReport: Bool; let createdAt: Date; let modifiedAt: Date
}
struct ReportMarkerRecord: Codable, Equatable {
    let id: UUID; let recordType: String; let recordID: UUID; let createdAt: Date
}

enum BackupError: LocalizedError {
    case passwordRequired, unsupportedFormat, authenticationFailed, verificationFailed
    case invalidContents(String), invalidRelationships(String), duplicateIdentifiers(String)

    var errorDescription: String? {
        switch self {
        case .passwordRequired: "Enter a backup password with at least 8 characters."
        case .unsupportedFormat: "This is not a supported Personal Health Journal backup."
        case .invalidContents(let detail): detail
        case .invalidRelationships(let detail): detail
        case .duplicateIdentifiers(let detail): "The backup contains duplicate \(detail)."
        case .authenticationFailed: "The password is incorrect or the backup has been altered."
        case .verificationFailed: "The saved backup could not be verified."
        }
    }
}

private struct EncryptedBackupEnvelope: Codable {
    let format: String
    let version: Int
    let iterations: Int
    let salt: Data
    let sealedData: Data
}

@MainActor
enum BackupService {
    private static let envelopeFormat = "PersonalHealthJournalEncryptedBackup"
    private static let iterations = 100_000

    static func capture(from context: ModelContext) throws -> HealthJournalBackup {
        let checkIns = try context.fetch(FetchDescriptor<DailyCheckIn>()).map {
            CheckInRecord(id: $0.id, entryDate: $0.entryDate, createdAt: $0.createdAt, modifiedAt: $0.modifiedAt,
                mood: $0.mood, anxiety: $0.anxiety, energy: $0.energy, irritability: $0.irritability,
                overwhelmed: $0.overwhelmed, motivation: $0.motivation, functionalImpact: $0.functionalImpact,
                mentalEffortTolerance: $0.mentalEffortTolerance, notes: $0.notes)
        }
        let definitions = try context.fetch(FetchDescriptor<SymptomDefinition>()).map {
            SymptomDefinitionRecord(id: $0.id, name: $0.name, category: $0.category, isBuiltIn: $0.isBuiltIn,
                isFavorite: $0.isFavorite, sortOrder: $0.sortOrder,
                healthKitMappingIdentifier: $0.healthKitMappingIdentifier, isActive: $0.isActive)
        }
        let observations = try context.fetch(FetchDescriptor<DailySymptomObservation>()).map {
            ObservationRecord(id: $0.id, checkInID: $0.checkInID, symptomDefinitionID: $0.symptomDefinitionID,
                severity: $0.severity, createdAt: $0.createdAt, modifiedAt: $0.modifiedAt)
        }
        let episodes = try context.fetch(FetchDescriptor<SymptomEpisode>()).map {
            EpisodeRecord(id: $0.id, symptomDefinitionID: $0.symptomDefinitionID, startDate: $0.startDate,
                endDate: $0.endDate, createdAt: $0.createdAt, modifiedAt: $0.modifiedAt, notes: $0.notes,
                patientMarkedForReport: $0.patientMarkedForReport)
        }
        let changes = try context.fetch(FetchDescriptor<SymptomChange>()).map {
            ChangeRecord(id: $0.id, episodeID: $0.episodeID, timestamp: $0.timestamp, severity: $0.severity, note: $0.note)
        }
        let medications = try context.fetch(FetchDescriptor<Medication>()).map {
            MedicationRecord(id: $0.id, name: $0.name, notes: $0.notes, isActive: $0.isActive,
                createdAt: $0.createdAt, modifiedAt: $0.modifiedAt)
        }
        let doses = try context.fetch(FetchDescriptor<MedicationDosePeriod>()).map {
            DosePeriodRecord(id: $0.id, medicationID: $0.medicationID, doseText: $0.doseText,
                frequencyText: $0.frequencyText, startDate: $0.startDate, endDate: $0.endDate,
                createdAt: $0.createdAt, modifiedAt: $0.modifiedAt)
        }
        let medicationEvents = try context.fetch(FetchDescriptor<MedicationEvent>()).map {
            MedicationEventRecord(id: $0.id, medicationID: $0.medicationID, eventType: $0.eventType,
                timestamp: $0.timestamp, notes: $0.notes, createdAt: $0.createdAt)
        }
        let journalEvents = try context.fetch(FetchDescriptor<JournalEvent>()).map {
            JournalEventRecord(id: $0.id, timestamp: $0.timestamp, category: $0.category, impact: $0.impact,
                notes: $0.notes, patientMarkedForReport: $0.patientMarkedForReport,
                createdAt: $0.createdAt, modifiedAt: $0.modifiedAt)
        }
        let markers = try context.fetch(FetchDescriptor<PatientReportMarker>()).map {
            ReportMarkerRecord(id: $0.id, recordType: $0.recordType, recordID: $0.recordID, createdAt: $0.createdAt)
        }
        let count = checkIns.count + definitions.count + observations.count + episodes.count + changes.count
            + medications.count + doses.count + medicationEvents.count + journalEvents.count + markers.count
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development"
        let backup = HealthJournalBackup(format: HealthJournalBackup.format,
            metadata: BackupMetadata(createdAt: .now, schemaVersion: HealthJournalBackup.requiredVersion(for: journalEvents),
                appVersion: version, recordCount: count), checkIns: checkIns, symptomDefinitions: definitions,
            observations: observations, episodes: episodes, changes: changes, medications: medications,
            dosePeriods: doses, medicationEvents: medicationEvents, journalEvents: journalEvents, reportMarkers: markers)
        try backup.validate()
        return backup
    }

    static func encryptedData(for backup: HealthJournalBackup, password: String) throws -> Data {
        guard password.count >= 8 else { throw BackupError.passwordRequired }
        try backup.validate()
        let salt = randomData(count: 16)
        let key = deriveKey(password: password, salt: salt, iterations: iterations)
        let plaintext = try JSONEncoder.backupEncoder.encode(backup)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else { throw BackupError.verificationFailed }
        return try JSONEncoder.backupEncoder.encode(EncryptedBackupEnvelope(
            format: envelopeFormat, version: 1, iterations: iterations, salt: salt, sealedData: combined
        ))
    }

    static func decryptAndValidate(_ data: Data, password: String) throws -> HealthJournalBackup {
        guard password.count >= 8 else { throw BackupError.passwordRequired }
        let envelope: EncryptedBackupEnvelope
        do { envelope = try JSONDecoder.backupDecoder.decode(EncryptedBackupEnvelope.self, from: data) }
        catch { throw BackupError.unsupportedFormat }
        guard envelope.format == envelopeFormat, envelope.version == 1,
              envelope.iterations == iterations, envelope.salt.count == 16 else {
            throw BackupError.unsupportedFormat
        }
        do {
            let key = deriveKey(password: password, salt: envelope.salt, iterations: envelope.iterations)
            let box = try AES.GCM.SealedBox(combined: envelope.sealedData)
            let plaintext = try AES.GCM.open(box, using: key)
            let backup = try JSONDecoder.backupDecoder.decode(HealthJournalBackup.self, from: plaintext)
            try backup.validate()
            return backup
        } catch let error as BackupError { throw error }
        catch { throw BackupError.authenticationFailed }
    }

    static func writeVerifiedBackup(_ data: Data, password: String, named name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name).appendingPathExtension("phjbackup")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        let saved = try Data(contentsOf: url)
        guard try decryptAndValidate(saved, password: password).metadata.recordCount >= 0 else {
            throw BackupError.verificationFailed
        }
        return url
    }

    static func restore(_ backup: HealthJournalBackup, into context: ModelContext) throws {
        try backup.validate()
        try context.transaction {
            try deleteAll(from: context)
            insert(backup, into: context)
            try context.save()
            let restored = try capture(from: context)
            guard sameContents(restored, backup) else { throw BackupError.verificationFailed }
        }
    }

    private static func sameContents(_ lhs: HealthJournalBackup, _ rhs: HealthJournalBackup) -> Bool {
        func sorted<T>(_ values: [T], id: (T) -> UUID) -> [T] {
            values.sorted { id($0).uuidString < id($1).uuidString }
        }
        return sorted(lhs.checkIns, id: \CheckInRecord.id) == sorted(rhs.checkIns, id: \CheckInRecord.id)
            && sorted(lhs.symptomDefinitions, id: \SymptomDefinitionRecord.id) == sorted(rhs.symptomDefinitions, id: \SymptomDefinitionRecord.id)
            && sorted(lhs.observations, id: \ObservationRecord.id) == sorted(rhs.observations, id: \ObservationRecord.id)
            && sorted(lhs.episodes, id: \EpisodeRecord.id) == sorted(rhs.episodes, id: \EpisodeRecord.id)
            && sorted(lhs.changes, id: \ChangeRecord.id) == sorted(rhs.changes, id: \ChangeRecord.id)
            && sorted(lhs.medications, id: \MedicationRecord.id) == sorted(rhs.medications, id: \MedicationRecord.id)
            && sorted(lhs.dosePeriods, id: \DosePeriodRecord.id) == sorted(rhs.dosePeriods, id: \DosePeriodRecord.id)
            && sorted(lhs.medicationEvents, id: \MedicationEventRecord.id) == sorted(rhs.medicationEvents, id: \MedicationEventRecord.id)
            && sorted(lhs.journalEvents, id: \JournalEventRecord.id) == sorted(rhs.journalEvents, id: \JournalEventRecord.id)
            && sorted(lhs.reportMarkers, id: \ReportMarkerRecord.id) == sorted(rhs.reportMarkers, id: \ReportMarkerRecord.id)
    }

    private static func deleteAll(from context: ModelContext) throws {
        try context.fetch(FetchDescriptor<PatientReportMarker>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<SymptomChange>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<DailySymptomObservation>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<SymptomEpisode>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<MedicationEvent>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<MedicationDosePeriod>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<JournalEvent>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<DailyCheckIn>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<SymptomDefinition>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<Medication>()).forEach(context.delete)
    }

    private static func insert(_ backup: HealthJournalBackup, into context: ModelContext) {
        backup.checkIns.forEach { r in
            let m = DailyCheckIn(entryDate: r.entryDate, notes: r.notes); m.id = r.id; m.createdAt = r.createdAt
            m.modifiedAt = r.modifiedAt; m.mood = r.mood; m.anxiety = r.anxiety; m.energy = r.energy
            m.irritability = r.irritability; m.overwhelmed = r.overwhelmed; m.motivation = r.motivation
            m.functionalImpact = r.functionalImpact; m.mentalEffortTolerance = r.mentalEffortTolerance; context.insert(m)
        }
        backup.symptomDefinitions.forEach { r in
            let m = SymptomDefinition(name: r.name, category: r.category, isBuiltIn: r.isBuiltIn,
                isFavorite: r.isFavorite, sortOrder: r.sortOrder,
                healthKitMappingIdentifier: r.healthKitMappingIdentifier, isActive: r.isActive); m.id = r.id; context.insert(m)
        }
        backup.observations.forEach { r in
            let m = DailySymptomObservation(checkInID: r.checkInID, symptomDefinitionID: r.symptomDefinitionID,
                severity: r.severity); m.id = r.id; m.createdAt = r.createdAt; m.modifiedAt = r.modifiedAt; context.insert(m)
        }
        backup.episodes.forEach { r in
            let m = SymptomEpisode(symptomDefinitionID: r.symptomDefinitionID, startDate: r.startDate,
                endDate: r.endDate, notes: r.notes); m.id = r.id; m.createdAt = r.createdAt; m.modifiedAt = r.modifiedAt
            m.patientMarkedForReport = r.patientMarkedForReport; context.insert(m)
        }
        backup.changes.forEach { r in
            let m = SymptomChange(episodeID: r.episodeID, timestamp: r.timestamp, severity: r.severity, note: r.note)
            m.id = r.id; context.insert(m)
        }
        backup.medications.forEach { r in
            let m = Medication(name: r.name, notes: r.notes, isActive: r.isActive); m.id = r.id
            m.createdAt = r.createdAt; m.modifiedAt = r.modifiedAt; context.insert(m)
        }
        backup.dosePeriods.forEach { r in
            let m = MedicationDosePeriod(medicationID: r.medicationID, doseText: r.doseText,
                frequencyText: r.frequencyText, startDate: r.startDate, endDate: r.endDate); m.id = r.id
            m.createdAt = r.createdAt; m.modifiedAt = r.modifiedAt; context.insert(m)
        }
        backup.medicationEvents.forEach { r in
            let m = MedicationEvent(medicationID: r.medicationID, eventType: r.eventType,
                timestamp: r.timestamp, notes: r.notes); m.id = r.id; m.createdAt = r.createdAt; context.insert(m)
        }
        backup.journalEvents.forEach { r in
            let m = JournalEvent(timestamp: r.timestamp, category: r.category, impact: r.impact,
                notes: r.notes, patientMarkedForReport: r.patientMarkedForReport); m.id = r.id
            m.createdAt = r.createdAt; m.modifiedAt = r.modifiedAt; context.insert(m)
        }
        backup.reportMarkers.forEach { r in
            let m = PatientReportMarker(recordType: r.recordType, recordID: r.recordID)
            m.id = r.id; m.createdAt = r.createdAt; context.insert(m)
        }
    }

    private static func randomData(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }
    private static func deriveKey(password: String, salt: Data, iterations: Int) -> SymmetricKey {
        var material = Data(password.utf8); material.append(salt)
        var digest = Data(SHA256.hash(data: material))
        for _ in 1..<iterations { var round = digest; round.append(salt); digest = Data(SHA256.hash(data: round)) }
        return SymmetricKey(data: digest)
    }
}

private extension JSONEncoder {
    static var backupEncoder: JSONEncoder { let value = JSONEncoder(); value.dateEncodingStrategy = .iso8601; return value }
}
private extension JSONDecoder {
    static var backupDecoder: JSONDecoder { let value = JSONDecoder(); value.dateDecodingStrategy = .iso8601; return value }
}
