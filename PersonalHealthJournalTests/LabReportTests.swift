import Foundation
import PDFKit
import XCTest
@testable import PersonalHealthJournal

final class LabReportTests: XCTestCase {
    private func sample(value: String = "12.70", id: String = "private-resource-key", day: String? = "2026-11-01") throws -> LabResult {
        let date = day.map { "\"effectiveDateTime\":\"\($0)\"," } ?? ""
        let json = """
        {
          "resourceType":"Observation", "status":"final",
          "code":{"text":"Example result"},
          \(date)
          "valueQuantity":{"value":\(value), "unit":"mg/L"},
          "referenceRange":[{"text":"Example interval"}],
          "subject":{"display":"Private subject"}, "note":[{"text":"Other notes"}]
        }
        """
        return try XCTUnwrap(LabResult.decode(
            data: Data(json.utf8), source: "Synthetic Lab", sourceID: "secret-source-id",
            resourceID: id, fallbackName: "Example"
        ).first)
    }

    private var range: StatisticsDateRange {
        let calendar = Calendar.current
        let day = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        return .lastDays(1, endingOn: day, calendar: calendar)
    }

    func testOnlyMatchingSourceDatesCanBeAddedToAReport() throws {
        let result = try sample()
        let undated = try sample(id: "undated", day: nil)
        let previous = try sample(id: "previous", day: "2026-10-31")
        let following = try sample(id: "following", day: "2026-11-02")
        var selection = LabSelection()
        XCTAssertTrue(selection.results(in: range).isEmpty)
        selection.replace(with: [previous, result, undated, following], in: range)
        XCTAssertEqual(selection.results(in: range), [result])
        XCTAssertTrue(selection.results(in: range.previousPeriod).isEmpty)
        XCTAssertEqual(ReportPDFDocument.laboratory([undated]).sections.first?.items.count, 1)
        selection.replace(with: [], in: range)
        XCTAssertTrue(selection.results(in: range).isEmpty)
    }

    func testChangedResultsRequireNewSelection() throws {
        let initial = try sample()
        let corrected = try sample(value: "14.05")
        XCTAssertEqual(initial.id, corrected.id)
        XCTAssertEqual(LabSelection.retainedIDs([initial], in: [initial]), [initial.id])
        XCTAssertTrue(LabSelection.retainedIDs([initial], in: [corrected]).isEmpty)
        XCTAssertTrue(LabSelection.retainedIDs([initial], in: []).isEmpty)
    }

    func testCancellingEditsCannotRestoreCorrectedOrRemovedResults() throws {
        let original = try sample()
        let unchanged = try sample(id: "unchanged")
        let withdrawn = try sample(id: "withdrawn")
        let corrected = try sample(value: "13.42")
        let newResult = try sample(id: "not-selected")
        var selection = LabSelection()
        selection.replace(with: [original, unchanged, withdrawn], in: range)
        selection.reconcile(with: [corrected, unchanged, newResult], in: range)
        XCTAssertEqual(selection.results(in: range), [unchanged])
        selection.reconcile(with: [], in: range)
        XCTAssertTrue(selection.results(in: range).isEmpty)
    }

    @MainActor
    func testOnlyReviewedLabFieldsReachProtectedPDF() throws {
        let result = try sample()
        let baseline = ReportPDFDocument(title: "Appointment Preparation", dateRange: "Nov 1, 2026", sections: [
            ReportPDFSection(title: "Questions", items: [ReportPDFItem(title: "Existing question", detail: nil)])
        ])
        XCTAssertEqual(baseline.addingLabs([]).sections.count, 1)
        let document = baseline.addingLabs([result])
        XCTAssertEqual(document.sections.count, 2)
        XCTAssertEqual(document.sections.last?.items.first?.title, result.reportItem.title)
        XCTAssertEqual(document.sections.last?.items.first?.detail, result.reportItem.detail)
        let export = try ReportPDFExporter.generate(document)
        defer { export.remove() }
        let attributes = try FileManager.default.attributesOfItem(atPath: export.url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let content = try XCTUnwrap(PDFDocument(url: export.url)?.string)
        for included in ["Existing question", "Example result", "12.70 mg/L", "2026-11-01",
                         "Synthetic Lab", "Example interval", "final"] {
            XCTAssertTrue(content.contains(included), included)
        }
        for excluded in ["secret-source-id", "private-resource-key", "Private subject", "Other notes"] {
            XCTAssertFalse(content.contains(excluded))
        }
        export.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: export.url.path))
    }

    func testAppHasClinicalUsageStringAndNoMandatoryTypes() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let reason = try XCTUnwrap(info["NSHealthClinicalHealthRecordsShareUsageDescription"] as? String)
        XCTAssertFalse(reason.isEmpty)
        XCTAssertNil(info["NSHealthRequiredReadAuthorizationTypeIdentifiers"])
    }
}
