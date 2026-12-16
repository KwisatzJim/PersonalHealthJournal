import Foundation

struct PortableExportFile: Equatable {
    let path: String
    let data: Data
}

struct PortableExportDocument: Codable {
    static let format = "PersonalHealthJournalPortableExport"
    static let formatVersion = 1

    let format: String
    let formatVersion: Int
    let exportedAt: Date
    let applicationSchemaVersion: Int
    let appVersion: String
    let recordCount: Int
    let records: HealthJournalBackup
}

enum PortableExportError: LocalizedError {
    case archiveTooLarge
    case unsupportedArchive
    case missingCompleteExport
    case unsupportedFormat
    case metadataMismatch
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .archiveTooLarge: "The portable export is too large to package."
        case .unsupportedArchive: "This is not a supported Personal Health Journal export ZIP."
        case .missingCompleteExport: "The ZIP does not contain json/complete-export.json."
        case .unsupportedFormat: "This portable export uses an unsupported format version."
        case .metadataMismatch: "The portable export metadata does not match its records."
        case .verificationFailed: "The portable export could not be verified after it was saved."
        }
    }
}

final class TemporaryShareExport: Identifiable, Sendable {
    let id: UUID
    let url: URL
    private let directory: URL

    fileprivate init(id: UUID, directory: URL, url: URL) {
        self.id = id
        self.directory = directory
        self.url = url
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    deinit { remove() }
}

struct TemporaryShareExportStore {
    static let directoryName = "PersonalHealthJournal-ShareExports"
    private static let launchName = UUID().uuidString
    private let temporaryDirectory: URL
    private let files = FileManager.default
    private var root: URL { temporaryDirectory.appendingPathComponent(Self.directoryName, isDirectory: true) }

    init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.temporaryDirectory = temporaryDirectory
    }

    func write(_ data: Data, filename: String) throws -> TemporaryShareExport {
        guard !filename.isEmpty, filename != ".", filename != "..", !filename.contains("/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let attributes: [FileAttributeKey: Any] = [
            .posixPermissions: 0o700, .protectionKey: FileProtectionType.complete
        ]
        try createPrivateDirectoryIfNeeded(root, attributes: attributes)
        let launch = root.appendingPathComponent(Self.launchName, isDirectory: true)
        try createPrivateDirectoryIfNeeded(launch, attributes: attributes)

        let id = UUID()
        let directory = launch.appendingPathComponent(id.uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: attributes)
        let export = TemporaryShareExport(id: id, directory: directory, url: directory.appendingPathComponent(filename))
        try data.write(to: export.url, options: [.atomic, .completeFileProtection])
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: export.url.path)
        return export
    }

    func purge(preservingCurrentLaunch: Bool = false) throws {
        let topLevel = try files.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: [])
        var firstError: Error?
        func attempt(_ cleanup: () throws -> Void) {
            do {
                try cleanup()
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // Another cleanup may already have removed the same entry.
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        for item in topLevel {
            let name = item.lastPathComponent
            if name == Self.directoryName {
                attempt {
                    guard try isPrivateDirectory(item) else { return }
                    for launch in try files.contentsOfDirectory(at: item, includingPropertiesForKeys: []) {
                        let launchName = launch.lastPathComponent
                        guard UUID(uuidString: launchName)?.uuidString == launchName,
                              !preservingCurrentLaunch || launchName != Self.launchName else { continue }
                        attempt {
                            if try isPrivateDirectory(launch) { try files.removeItem(at: launch) }
                        }
                    }
                }
            } else if Self.isLegacyExportName(name) {
                attempt {
                    let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    if values.isRegularFile == true, values.isSymbolicLink != true { try files.removeItem(at: item) }
                }
            }
        }
        if let firstError { throw firstError }
    }

    private func createPrivateDirectoryIfNeeded(_ url: URL, attributes: [FileAttributeKey: Any]) throws {
        if files.fileExists(atPath: url.path) {
            guard try isPrivateDirectory(url) else { throw CocoaError(.fileWriteNoPermission) }
        } else {
            try files.createDirectory(at: url, withIntermediateDirectories: false, attributes: attributes)
        }
    }

    private func isPrivateDirectory(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func isLegacyExportName(_ name: String) -> Bool {
        let pattern = #"\A(?:HealthJournal-[0-9]{4}-[0-9]{2}-[0-9]{2}\.zip|(?:Psychiatry|Primary-Care|Complete)-Report-[0-9]{4}-[0-9]{2}-[0-9]{2}\.pdf)\z"#
        return name.range(of: pattern, options: .regularExpression) != nil
    }
}

@MainActor
enum PortableExportService {
    static func makeFiles(from snapshot: HealthJournalBackup, exportedAt: Date = .now) throws -> [PortableExportFile] {
        try snapshot.validate()
        let document = PortableExportDocument(
            format: PortableExportDocument.format,
            formatVersion: PortableExportDocument.formatVersion,
            exportedAt: exportedAt,
            applicationSchemaVersion: snapshot.metadata.schemaVersion,
            appVersion: snapshot.metadata.appVersion,
            recordCount: snapshot.metadata.recordCount,
            records: snapshot
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        let assessments = snapshot.journalEvents.filter { ManualAssessmentKind.matches($0.category) }
        let questions = snapshot.journalEvents.filter { AppointmentQuestion.matches($0.category) }
        let events = snapshot.journalEvents.filter { !JournalEventCategory.isDedicatedRecord($0.category) }
        var files = [
            textFile("README.txt", readme(exportedAt: exportedAt, recordCount: snapshot.metadata.recordCount)),
            PortableExportFile(path: "json/complete-export.json", data: try encoder.encode(document)),
            csvFile("data/checkins.csv", headers: ["id", "entry_date", "created_at", "modified_at", "mood", "anxiety", "energy", "irritability", "overwhelmed", "motivation", "functional_impact", "mental_effort_tolerance", "notes"], rows: snapshot.checkIns.map { [$0.id, $0.entryDate, $0.createdAt, $0.modifiedAt, $0.mood, $0.anxiety, $0.energy, $0.irritability, $0.overwhelmed, $0.motivation, $0.functionalImpact, $0.mentalEffortTolerance, $0.notes] }),
            csvFile("data/symptoms.csv", headers: ["id", "name", "category", "is_built_in", "is_favorite", "sort_order", "healthkit_mapping_identifier", "is_active"], rows: snapshot.symptomDefinitions.map { [$0.id, $0.name, $0.category, $0.isBuiltIn, $0.isFavorite, $0.sortOrder, $0.healthKitMappingIdentifier, $0.isActive] }),
            csvFile("data/daily-symptom-observations.csv", headers: ["id", "checkin_id", "symptom_id", "severity", "created_at", "modified_at"], rows: snapshot.observations.map { [$0.id, $0.checkInID, $0.symptomDefinitionID, $0.severity, $0.createdAt, $0.modifiedAt] }),
            csvFile("data/symptom-episodes.csv", headers: ["id", "symptom_id", "start_date", "end_date", "created_at", "modified_at", "notes", "patient_marked_for_report"], rows: snapshot.episodes.map { [$0.id, $0.symptomDefinitionID, $0.startDate, $0.endDate, $0.createdAt, $0.modifiedAt, $0.notes, $0.patientMarkedForReport] }),
            csvFile("data/symptom-severity-changes.csv", headers: ["id", "episode_id", "timestamp", "severity", "note"], rows: snapshot.changes.map { [$0.id, $0.episodeID, $0.timestamp, $0.severity, $0.note] }),
            csvFile("data/medications.csv", headers: ["id", "name", "notes", "is_active", "created_at", "modified_at"], rows: snapshot.medications.map { [$0.id, $0.name, $0.notes, $0.isActive, $0.createdAt, $0.modifiedAt] }),
            csvFile("data/medication-dose-periods.csv", headers: ["id", "medication_id", "dose_text", "frequency_text", "start_date", "end_date", "created_at", "modified_at"], rows: snapshot.dosePeriods.map { [$0.id, $0.medicationID, $0.doseText, $0.frequencyText, $0.startDate, $0.endDate, $0.createdAt, $0.modifiedAt] }),
            csvFile("data/medication-events.csv", headers: ["id", "medication_id", "event_type", "timestamp", "notes", "created_at"], rows: snapshot.medicationEvents.map { [$0.id, $0.medicationID, $0.eventType, $0.timestamp, $0.notes, $0.createdAt] }),
            csvFile("data/life-events.csv", headers: ["id", "timestamp", "category", "impact", "notes", "patient_marked_for_report", "created_at", "modified_at"], rows: events.map { [$0.id, $0.timestamp, $0.category, $0.impact, $0.notes, $0.patientMarkedForReport, $0.createdAt, $0.modifiedAt] }),
            csvFile("data/report-markers.csv", headers: ["id", "record_type", "record_id", "created_at"], rows: snapshot.reportMarkers.map { [$0.id, $0.recordType, $0.recordID, $0.createdAt] })
        ]
        if !questions.isEmpty {
            files.append(csvFile("data/appointment-questions.csv",
                headers: ["id", "timestamp", "question", "created_at", "modified_at"],
                rows: questions.map { [$0.id, $0.timestamp, $0.notes, $0.createdAt, $0.modifiedAt] }))
        }
        if !assessments.isEmpty {
            files.append(csvFile("data/manual-assessments.csv",
                headers: ["id", "timestamp", "category", "result", "created_at", "modified_at"],
                rows: assessments.map { [$0.id, $0.timestamp, $0.category, $0.notes, $0.createdAt, $0.modifiedAt] }))
        }
        return files
    }

    static func createArchive(
        from snapshot: HealthJournalBackup, exportedAt: Date = .now,
        store: TemporaryShareExportStore = TemporaryShareExportStore()
    ) throws -> TemporaryShareExport {
        let files = try makeFiles(from: snapshot, exportedAt: exportedAt)
        let archive = try ZipArchive.make(files)
        let filename = "HealthJournal-\(exportedAt.formatted(.iso8601.year().month().day())).zip"
        let export = try store.write(archive, filename: filename)
        guard try Data(contentsOf: export.url) == archive else { throw PortableExportError.verificationFailed }
        return export
    }

    static func validatedSnapshot(from archive: Data) throws -> HealthJournalBackup {
        let entries = try ZipArchive.read(archive)
        guard let json = entries["json/complete-export.json"] else {
            throw PortableExportError.missingCompleteExport
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document: PortableExportDocument
        do {
            document = try decoder.decode(PortableExportDocument.self, from: json)
        } catch {
            throw PortableExportError.unsupportedFormat
        }
        guard document.format == PortableExportDocument.format,
              document.formatVersion == PortableExportDocument.formatVersion else {
            throw PortableExportError.unsupportedFormat
        }
        guard document.applicationSchemaVersion == document.records.metadata.schemaVersion,
              document.appVersion == document.records.metadata.appVersion,
              document.recordCount == document.records.metadata.recordCount else {
            throw PortableExportError.metadataMismatch
        }
        try document.records.validate()
        return document.records
    }

    private static func textFile(_ path: String, _ text: String) -> PortableExportFile {
        PortableExportFile(path: path, data: Data(text.utf8))
    }

    private static func csvFile(_ path: String, headers: [String], rows: [[Any?]]) -> PortableExportFile {
        let lines = [headers] + rows.map { $0.map(csvValue) }
        return textFile(path, lines.map { $0.map(escapeCSV).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n")
    }

    private static func csvValue(_ value: Any?) -> String {
        guard let value else { return "" }
        if let date = value as? Date { return ISO8601DateFormatter.portable.string(from: date) }
        if let uuid = value as? UUID { return uuid.uuidString.lowercased() }
        if let bool = value as? Bool { return bool ? "true" : "false" }
        return String(describing: value)
    }

    private static func escapeCSV(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func readme(exportedAt: Date, recordCount: Int) -> String {
        """
        PERSONAL HEALTH JOURNAL PORTABLE EXPORT
        Format version: \(PortableExportDocument.formatVersion)
        Exported at: \(ISO8601DateFormatter.portable.string(from: exportedAt))
        Total app-owned records: \(recordCount)

        IMPORTANT
        This ZIP is not encrypted. It may contain sensitive health notes. Store and share it carefully.
        It contains application-owned records only. It does not contain Apple Health's raw database or imported HealthKit measurements.

        CONTENTS
        json/complete-export.json
          Complete structured export. Its top-level format and formatVersion identify this specification.
          records contains every app-owned record and preserves UUID relationships.

        data/checkins.csv
          Daily check-ins, ratings, functioning fields, and notes.
        data/symptoms.csv
          Built-in and custom symptom definitions.
        data/daily-symptom-observations.csv
          Symptom ratings linked by checkin_id and symptom_id.
        data/symptom-episodes.csv
          Symptom episodes linked by symptom_id.
        data/symptom-severity-changes.csv
          Severity history linked by episode_id.
        data/medications.csv
          Medication definitions.
        data/medication-dose-periods.csv
          Dose history linked by medication_id.
        data/medication-events.csv
          Medication events linked by medication_id.
        data/life-events.csv
          Journal and life events.
        data/appointment-questions.csv (when recorded)
          Saved questions. In JSON these are journalEvents with category Appointment Question.
        data/manual-assessments.csv (when recorded)
          Manually entered assessments. In JSON these are journalEvents with Assessment categories.
        data/report-markers.csv
          Patient-selected report markers linked by record_type and record_id.

        SCHEMA CONVENTIONS
        Dates use ISO 8601. UUIDs are stable record identifiers. Empty CSV fields represent missing optional values.
        Boolean values are true or false. Rating and severity fields retain the application's stored integer values.
        CSV follows RFC 4180-style quoting: commas, quotes, and line breaks are enclosed in quotes; embedded quotes are doubled.
        JSON is authoritative when reconstructing relationships; CSV is intended for long-term human and spreadsheet portability.
        """
    }
}

private enum ZipArchive {
    static func make(_ files: [PortableExportFile]) throws -> Data {
        var archive = Data()
        var central = Data()
        for file in files {
            let name = Data(file.path.utf8)
            guard name.count <= Int(UInt16.max), file.data.count <= Int(UInt32.max), archive.count <= Int(UInt32.max) else {
                throw PortableExportError.archiveTooLarge
            }
            let crc = crc32(file.data)
            let offset = UInt32(archive.count)
            archive.appendLE(UInt32(0x04034b50)); archive.appendLE(UInt16(20)); archive.appendLE(UInt16(0x0800))
            archive.appendLE(UInt16(0)); archive.appendLE(UInt16(0)); archive.appendLE(UInt16(0)); archive.appendLE(crc)
            archive.appendLE(UInt32(file.data.count)); archive.appendLE(UInt32(file.data.count)); archive.appendLE(UInt16(name.count))
            archive.appendLE(UInt16(0)); archive.append(name); archive.append(file.data)

            central.appendLE(UInt32(0x02014b50)); central.appendLE(UInt16(20)); central.appendLE(UInt16(20)); central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(crc)
            central.appendLE(UInt32(file.data.count)); central.appendLE(UInt32(file.data.count)); central.appendLE(UInt16(name.count))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(UInt32(0)); central.appendLE(offset); central.append(name)
        }
        guard files.count <= Int(UInt16.max), central.count <= Int(UInt32.max), archive.count <= Int(UInt32.max) else {
            throw PortableExportError.archiveTooLarge
        }
        let centralOffset = UInt32(archive.count)
        archive.append(central)
        archive.appendLE(UInt32(0x06054b50)); archive.appendLE(UInt16(0)); archive.appendLE(UInt16(0))
        archive.appendLE(UInt16(files.count)); archive.appendLE(UInt16(files.count)); archive.appendLE(UInt32(central.count))
        archive.appendLE(centralOffset); archive.appendLE(UInt16(0))
        return archive
    }

    static func read(_ archive: Data) throws -> [String: Data] {
        var entries: [String: Data] = [:]
        var offset = 0
        while offset + 4 <= archive.count {
            let signature: UInt32 = try archive.readLE(at: offset)
            if signature == 0x02014b50 || signature == 0x06054b50 { break }
            guard signature == 0x04034b50, offset + 30 <= archive.count else {
                throw PortableExportError.unsupportedArchive
            }
            let flags: UInt16 = try archive.readLE(at: offset + 6)
            let method: UInt16 = try archive.readLE(at: offset + 8)
            let expectedCRC: UInt32 = try archive.readLE(at: offset + 14)
            let compressedSize: UInt32 = try archive.readLE(at: offset + 18)
            let uncompressedSize: UInt32 = try archive.readLE(at: offset + 22)
            let nameLength: UInt16 = try archive.readLE(at: offset + 26)
            let extraLength: UInt16 = try archive.readLE(at: offset + 28)
            guard flags & 0x0008 == 0, method == 0, compressedSize == uncompressedSize else {
                throw PortableExportError.unsupportedArchive
            }
            let nameStart = offset + 30
            let dataStart = nameStart + Int(nameLength) + Int(extraLength)
            let dataEnd = dataStart + Int(compressedSize)
            guard dataEnd <= archive.count,
                  let name = String(data: archive[nameStart..<(nameStart + Int(nameLength))], encoding: .utf8),
                  !name.isEmpty, entries[name] == nil else {
                throw PortableExportError.unsupportedArchive
            }
            let data = Data(archive[dataStart..<dataEnd])
            guard crc32(data) == expectedCRC else { throw PortableExportError.unsupportedArchive }
            entries[name] = data
            offset = dataEnd
        }
        guard !entries.isEmpty else { throw PortableExportError.unsupportedArchive }
        return entries
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xedb88320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }

    func readLE<T: FixedWidthInteger>(at offset: Int) throws -> T {
        guard offset >= 0, offset + MemoryLayout<T>.size <= count else {
            throw PortableExportError.unsupportedArchive
        }
        return self[offset..<(offset + MemoryLayout<T>.size)].enumerated().reduce(T.zero) { value, item in
            value | (T(item.element) << T(item.offset * 8))
        }
    }
}

private extension ISO8601DateFormatter {
    static let portable: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
