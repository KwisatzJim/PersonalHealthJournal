import Foundation
import XCTest
@testable import PersonalHealthJournal

final class LabResultTests: XCTestCase {
    func testQuantityPreservesPrecisionComparatorSourceAndCalendarDate() throws {
        let result = try XCTUnwrap(decode("""
            {
              "resourceType": "Observation",
              "status": "final",
              "code": {"text": "Hemoglobin A1c"},
              "effectiveDateTime": "2026-10-14T23:38:00-07:00",
              "issued": "2026-10-16T09:00:00Z",
              "valueQuantity": {
                "value": 5.700,
                "comparator": "<",
                "unit": "%",
                "system": "http://unitsofmeasure.org",
                "code": "%"
              },
              "referenceRange": [
                {"low": {"value": 4.0, "unit": "%"}, "high": {"value": 5.60, "unit": "%"}},
                {
                  "text": "See this laboratory's method-specific interval",
                  "type": {"text": "Method-specific"},
                  "appliesTo": [{"text": "Adult reference population"}]
                }
              ],
              "subject": {"display": "Unrelated patient identifier"},
              "note": [{"text": "Unrelated internal note"}],
              "text": {"status": "generated", "div": "<div>Unrelated narrative</div>"}
            }
            """).first)

        XCTAssertEqual(result.name, "Hemoglobin A1c")
        XCTAssertEqual(result.source, "Synthetic Laboratory")
        XCTAssertEqual(result.value, "< 5.700 %")
        XCTAssertTrue(result.dateText.contains("2026-10-14T23:38:00-07:00"))
        XCTAssertEqual(result.date, ISO8601DateFormatter().date(from: "2026-10-14T00:00:00Z"))
        XCTAssertEqual(result.referenceRanges.count, 2)
        XCTAssertTrue(result.referenceRanges[0].contains("4.0"))
        XCTAssertTrue(result.referenceRanges[0].contains("5.60"))
        XCTAssertTrue(result.referenceRanges[0].contains("%"))
        XCTAssertTrue(result.referenceRanges[1].contains("See this laboratory's method-specific interval"))
        XCTAssertTrue(result.referenceRanges[1].contains("Method-specific"))
        XCTAssertTrue(result.referenceRanges[1].contains("Adult reference population"))
        let presentation = ([result.name, result.value, result.source, result.status, result.dateText] + result.referenceRanges)
            .joined(separator: "\n")
        for unrelated in ["Unrelated patient identifier", "Unrelated internal note", "Unrelated narrative"] {
            XCTAssertFalse(presentation.contains(unrelated))
        }
    }

    func testDateFilteringUsesTheResultCalendarDayAcrossTimeZones() throws {
        let result = try XCTUnwrap(decode("""
            {
              "resourceType": "Observation",
              "status": "final",
              "code": {"text": "Synthetic glucose result"},
              "effectiveDateTime": "2026-10-14T23:38:00-07:00",
              "valueQuantity": {"value": 86, "unit": "mg/dL"}
            }
            """).first)
        for zone in ["Pacific/Honolulu", "Pacific/Auckland"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 14)))
            let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
            let next = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: end))

            XCTAssertTrue(result.isInDateRange(.init(start: start, end: end), calendar: calendar), zone)
            XCTAssertFalse(result.isInDateRange(.init(start: end, end: next), calendar: calendar), zone)
        }
    }

    func testQualitativeResultAndIssuedDateStaySeparateFromCollection() throws {
        let result = try XCTUnwrap(decode("""
            {
              "resourceType": "Observation",
              "status": "preliminary",
              "code": {"coding": [{"display": "Urinalysis Protein"}]},
              "issued": "2026-09-08T10:00:00+02:00",
              "valueCodeableConcept": {"text": "Negative"},
              "referenceRange": [{"text": "Negative"}]
            }
            """).first)

        XCTAssertEqual(result.name, "Urinalysis Protein")
        XCTAssertEqual(result.value, "Negative")
        XCTAssertEqual(result.referenceRanges, ["Negative"])
        XCTAssertTrue(result.status.lowercased().contains("preliminary"))
        XCTAssertTrue(result.dateText.lowercased().contains("issued"))
        XCTAssertTrue(result.dateText.contains("2026-09-08T10:00:00+02:00"))
        XCTAssertNil(result.date)
    }

    func testReferencedSpecimenProvidesCollectionDate() throws {
        let result = try XCTUnwrap(decode("""
            {
              "resourceType": "Observation",
              "status": "final",
              "code": {"text": "Synthetic glucose result"},
              "effectiveDateTime": "2026-10-15T11:00:00Z",
              "specimen": {"reference": "#specimen-1"},
              "contained": [
                {
                  "resourceType": "Specimen",
                  "id": "unrelated",
                  "collection": {"collectedDateTime": "2026-10-12T17:00:00Z"}
                },
                {
                  "resourceType": "Specimen",
                  "id": "specimen-1",
                  "collection": {"collectedDateTime": "2026-10-14T22:00:00-07:00"}
                }
              ],
              "valueQuantity": {"value": 86, "unit": "mg/dL"}
            }
            """).first)

        XCTAssertTrue(result.dateText.lowercased().contains("collected"))
        XCTAssertTrue(result.dateText.contains("2026-10-14T22:00:00-07:00"))
        XCTAssertFalse(result.dateText.contains("2026-10-12"))
        XCTAssertEqual(result.date, ISO8601DateFormatter().date(from: "2026-10-14T00:00:00Z"))
    }

    func testTextResultKeepsMissingDateAndReferenceRangeUnknown() throws {
        let result = try XCTUnwrap(decode("""
            {
              "resourceType": "Observation",
              "status": "final",
              "valueString": "Unable to quantify"
            }
            """).first)

        XCTAssertEqual(result.name, "Synthetic Observation")
        XCTAssertEqual(result.value, "Unable to quantify")
        XCTAssertNil(result.date)
        XCTAssertTrue(result.referenceRanges.isEmpty)
    }

    func testPanelKeepsComponentsAndReferenceRangesSeparate() throws {
        let results = decode(panel)
        XCTAssertEqual(results.count, 2)
        let first = try XCTUnwrap(results.first { $0.name.contains("Total Cholesterol") })
        let second = try XCTUnwrap(results.first { $0.name.contains("Triglycerides") })

        XCTAssertTrue(first.name.contains("Lipid Panel"))
        XCTAssertTrue(second.name.contains("Lipid Panel"))
        XCTAssertTrue(first.value.contains("160.00"))
        XCTAssertTrue(first.value.contains("mg/dL"))
        XCTAssertTrue(second.value.contains("75.0"))
        XCTAssertTrue(second.value.contains("mg/dL"))
        XCTAssertEqual(first.referenceRanges.count, 1)
        XCTAssertTrue(first.referenceRanges[0].contains("200"))
        XCTAssertEqual(second.referenceRanges.count, 1)
        XCTAssertTrue(second.referenceRanges[0].contains("150"))
        XCTAssertFalse(first.referenceRanges[0].contains("150"))
        XCTAssertFalse(second.referenceRanges[0].contains("200"))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.date, ISO8601DateFormatter().date(from: "2026-05-04T00:00:00Z"))
        XCTAssertEqual(first.date, second.date)
        XCTAssertTrue(first.dateText.contains("2026-05-04"))
        XCTAssertTrue(second.dateText.contains("2026-05-04"))
    }

    func testStableIDsScopeTheSameResourceIDToItsSource() {
        let original = decode(panel)
        XCTAssertEqual(original.map(\.id), decode(panel).map(\.id))
        let anotherSource = decode(panel, sourceID: "org.example.second")
        let anotherRecord = decode(panel, resourceID: "new-synthetic-observation")

        XCTAssertEqual(original.count, 2)
        XCTAssertEqual(anotherSource.count, 2)
        XCTAssertEqual(anotherRecord.count, 2)
        XCTAssertTrue(Set(original.map(\.id)).isDisjoint(with: anotherSource.map(\.id)))
        XCTAssertTrue(Set(original.map(\.id)).isDisjoint(with: anotherRecord.map(\.id)))
        XCTAssertFalse(original.contains { $0.id == $0.name })
    }

    func testExcludedStatusesAndUnsupportedResourcesProduceNoRows() {
        for status in ["cancelled", "entered-in-error"] {
            XCTAssertTrue(decode("""
                {
                  "resourceType": "Observation",
                  "status": "\(status)",
                  "code": {"text": "Synthetic result"},
                  "valueString": "Excluded value"
                }
                """).isEmpty, status)
        }
        XCTAssertTrue(decode("""
            {
              "resourceType": "DiagnosticReport",
              "status": "final",
              "conclusion": "Not an observation"
            }
            """).isEmpty)
        XCTAssertTrue(decode("""
            {"resourceType": "Observation", "valueString": "No status"}
            """).isEmpty)
        XCTAssertTrue(decode("""
            {"resourceType": "Observation", "status": "unsupported", "valueString": "Unknown status"}
            """).isEmpty)
        XCTAssertTrue(decode("not JSON").isEmpty)
        XCTAssertTrue(decode("[]").isEmpty)
    }

    func testUnknownModifierExtensionKeepsTheAffectedResultOut() {
        let unsafeObservation = """
            {
              "resourceType": "Observation",
              "status": "final",
              "modifierExtension": [{"url": "https://example.test/unknown", "valueBoolean": true}],
              "valueString": "Value with unknown clinical meaning"
            }
            """
        XCTAssertTrue(decode(unsafeObservation).isEmpty)
        let results = decode("""
            {
              "resourceType": "Observation",
              "status": "final",
              "code": {"text": "Synthetic Panel"},
              "component": [
                {"code": {"text": "Safe component"}, "valueString": "Recorded value"},
                {
                  "code": {"text": "Unsupported component"},
                  "modifierExtension": [{"url": "https://example.test/unknown", "valueBoolean": true}],
                  "valueString": "Value with unknown clinical meaning"
                }
              ]
            }
            """)
        XCTAssertEqual(results.map(\.value), ["Recorded value"])
    }

    func testUnreadableSuppliedReferenceIsNeverPresentedAsAnOpenInterval() throws {
        let result = try XCTUnwrap(decode("""
            {"resourceType":"Observation","status":"final","valueString":"Example",
             "referenceRange":[{"low":{"value":2},"high":{"value":"5"}},
                               {"modifierExtension":[{}],"text":"Do not display"},
                               {"low":{"value":1},"age":{"low":{"value":"bad"}}}]}
            """).first)
        XCTAssertEqual(result.referenceRanges.count, 3)
        XCTAssertTrue(result.referenceRanges.allSatisfy { $0.contains("Unable to display") })
    }

    func testPartialCollectionFallsBackToObservedDay() throws {
        for collection in [#"{"collectedDateTime":"2026-10"}"#, #"{"collectedPeriod":{"end":"2026-10-14"}}"#] {
            let result = try XCTUnwrap(decode("""
                {"resourceType":"Observation","status":"final","valueString":"Example",
                 "effectiveDateTime":"2026-10-15","specimen":{"reference":"#sample"},
                 "contained":[{"id":"sample","resourceType":"Specimen","collection":\(collection)}]}
                """).first)
            XCTAssertTrue(result.dateText.contains("Collected"))
            XCTAssertTrue(result.dateText.contains("Observed 2026-10-15"))
            XCTAssertEqual(result.date, ISO8601DateFormatter().date(from: "2026-10-15T00:00:00Z"))
        }
    }

    func testInvalidatedSpecimenDoesNotOverrideObservedDate() throws {
        let result = try XCTUnwrap(decode("""
            {"resourceType":"Observation","status":"final","valueString":"Example",
             "effectiveDateTime":"2026-10-15","specimen":{"reference":"#sample"},
             "contained":[{"id":"sample","resourceType":"Specimen","status":"entered-in-error",
                            "collection":{"collectedDateTime":"2026-10-14"}}]}
            """).first)
        XCTAssertEqual(result.dateText, "Observed 2026-10-15")
    }

    func testConflictingOrMalformedValuesAreNotOfferedForSharing() {
        for fields in [
            #""valueQuantity":{"value":1,"unit":42}"#,
            #""valueQuantity":{"value":1,"comparator":"approximate"}"#,
            #""valueString":42"#,
            #""valueString":"Example","valueBoolean":true"#,
            #""valueString":"Example","dataAbsentReason":{"text":"unavailable"}"#
        ] {
            XCTAssertTrue(decode("""
            {"resourceType":"Observation","status":"final",\(fields)}
            """).isEmpty)
        }
    }

    private var panel: String {
        """
        {
          "resourceType": "Observation",
          "status": "final",
          "code": {"text": "Lipid Panel"},
          "effectivePeriod": {"start": "2026-05-04", "end": "2026-05-05"},
          "referenceRange": [{"text": "Parent range must stay with the parent result"}],
          "component": [
            {
              "code": {"text": "Total Cholesterol"},
              "valueQuantity": {"value": 160.00, "unit": "mg/dL"},
              "referenceRange": [{"high": {"value": 200, "unit": "mg/dL"}}]
            },
            {
              "code": {"text": "Triglycerides"},
              "valueQuantity": {"value": 75.0, "system": "http://unitsofmeasure.org", "code": "mg/dL"},
              "referenceRange": [{"high": {"value": 150, "unit": "mg/dL"}}]
            }
          ]
        }
        """
    }

    private func decode(
        _ json: String,
        sourceID: String = "org.example.lab",
        resourceID: String = "synthetic-observation"
    ) -> [LabResult] {
        LabResult.decode(
            data: Data(json.utf8), source: "Synthetic Laboratory", sourceID: sourceID,
            resourceID: resourceID, fallbackName: "Synthetic Observation"
        )
    }
}
