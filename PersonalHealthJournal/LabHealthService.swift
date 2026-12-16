import Combine
import Foundation
import HealthKit

struct LabHistory: Sendable {
    let results: [LabResult]
    let limited: Bool
    let skipped: Int
}

@MainActor
final class LabHealthService: ObservableObject {
    private let store = HKHealthStore()

    var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable() && store.supportsHealthRecords()
    }

    func request() async throws {
        try await store.requestAuthorization(toShare: [], read: [labType()])
    }

    func load() async throws -> LabHistory {
        let type = try labType()
        let cutoff: Date?
        if #available(iOS 27.0, *) {
            cutoff = try await store.earliestAuthorizedSampleDate(for: [type])[type]
        } else {
            cutoff = nil
        }
        try Task.checkCancellation()

        // HealthKit dates describe when a record entered Health. The decoder
        // obtains the clinical date from the observation itself.
        let predicate = cutoff.map {
            HKQuery.predicateForSamples(withStart: $0, end: nil, options: .strictEndDate)
        }
        let query = HKSampleQueryDescriptor(
            predicates: [.clinicalRecord(type: type, predicate: predicate)],
            sortDescriptors: []
        )
        let records: [HKClinicalRecord]
        do {
            records = try await query.result(for: store)
        } catch let error as HKError where error.code == .errorNoData {
            try Task.checkCancellation()
            return LabHistory(results: [], limited: cutoff != nil, skipped: 0)
        }
        try Task.checkCancellation()

        let decoder = Task.detached(priority: .userInitiated) {
            try Self.decode(records, cutoff: cutoff)
        }
        return try await withTaskCancellationHandler {
            let history = try await decoder.value
            try Task.checkCancellation()
            return history
        } onCancel: {
            decoder.cancel()
        }
    }

    private func labType() throws -> HKClinicalType {
        guard isAvailable, let type = HKObjectType.clinicalType(forIdentifier: .labResultRecord) else {
            throw ClinicalError.unavailable
        }
        return type
    }

    private enum ClinicalError: LocalizedError {
        case unavailable

        var errorDescription: String? { "Health Records are unavailable on this device." }
    }

    private struct ObservationID: Hashable {
        let source: HKSource
        let resourceID: String
    }

    private struct Observation {
        let resource: HKFHIRResource
        let importedAt: Date
        let displayName: String
        var conflicts = false
    }

    private nonisolated static func decode(_ records: [HKClinicalRecord], cutoff: Date?) throws -> LabHistory {
        var latest: [ObservationID: Observation] = [:]
        var skipped = 0

        for record in records {
            try Task.checkCancellation()
            if let cutoff, record.endDate < cutoff { continue }
            guard let resource = record.fhirResource, resource.resourceType == .observation,
                  !resource.identifier.isEmpty else {
                skipped += 1
                continue
            }
            let id = ObservationID(source: record.sourceRevision.source, resourceID: resource.identifier)
            let observation = Observation(
                resource: resource, importedAt: record.endDate, displayName: record.displayName
            )
            // Keep the latest copy before decoding. A correction can invalidate
            // an earlier result, so an unreadable latest copy cannot fall back.
            guard var previous = latest[id], previous.importedAt >= observation.importedAt else {
                latest[id] = observation
                continue
            }
            if previous.importedAt == observation.importedAt, previous.resource.data != resource.data {
                previous.conflicts = true
                latest[id] = previous
            }
        }

        var results: [LabResult] = []
        for (id, observation) in latest {
            try Task.checkCancellation()
            guard !observation.conflicts else {
                skipped += 1
                continue
            }
            let parsed = LabResult.decode(
                data: observation.resource.data,
                source: id.source.name,
                sourceID: id.source.bundleIdentifier,
                resourceID: id.resourceID,
                fallbackName: observation.displayName
            )
            if parsed.isEmpty { skipped += 1 }
            results.append(contentsOf: parsed)
        }
        results.sort {
            if $0.date != $1.date { return ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            let nameOrder = $0.name.localizedStandardCompare($1.name)
            return nameOrder == .orderedSame ? $0.id < $1.id : nameOrder == .orderedAscending
        }
        return LabHistory(results: results, limited: cutoff != nil, skipped: skipped)
    }
}
