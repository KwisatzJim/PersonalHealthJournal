import CoreText
import SwiftUI
import UIKit

struct ReportPDFItem {
    let title: String
    let detail: String?
}

struct ReportPDFSection {
    let title: String
    let items: [ReportPDFItem]
}

struct ReportPDFDocument {
    let title: String
    let dateRange: String
    let sections: [ReportPDFSection]

    static func symptoms(entries: [SymptomReportEntry], dateRange: String) -> Self {
        let items = entries.map { entry in
            ReportPDFItem(
                title: "\(entry.timestampText) | \(entry.name) | Severity: \(entry.severityText)",
                detail: entry.notes
            )
        }
        return Self(title: "Symptom Report", dateRange: dateRange,
                    sections: [ReportPDFSection(title: "Symptoms", items: items)])
    }

    static func from(
        report: ReportData,
        dateRange: String,
        aiNarrative: String? = nil,
        journalExcerpts: [ReportPDFItem] = [],
        includeLifeEvents: Bool = false,
        includeDetailedAppendix: Bool = false
    ) -> ReportPDFDocument {
        if report.type == .lifeEvents {
            let items = report.notableEvents.filter { $0.category == "Life Event" }.map { event in
                let timestamp = event.date.formatted(date: .abbreviated, time: .shortened)
                let impact = event.impact.map { " | Impact: " + impactLabel($0) } ?? ""
                return ReportPDFItem(title: "\(timestamp) | \(event.title)\(impact)", detail: event.detail)
            }
            return ReportPDFDocument(
                title: report.type.title, dateRange: dateRange,
                sections: [ReportPDFSection(title: "Life Events", items: items)]
            )
        }

        var sections: [ReportPDFSection] = []

        if let aiNarrative, !aiNarrative.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append(ReportPDFSection(
                title: "AI-generated summary of recorded data",
                items: [ReportPDFItem(title: "Optional narrative", detail: aiNarrative)]
            ))
        }

        sections.append(ReportPDFSection(title: "Overview", items: report.coverage.map {
            ReportPDFItem(title: $0.label, detail: "\($0.recordedDays) / \($0.expectedDays) days")
        }))

        let metrics = report.metrics.map {
            ReportPDFItem(title: $0.label, detail: summaryText($0.summary))
        }
        sections.append(ReportPDFSection(
            title: report.type == .primaryCare ? "Functioning" : "Mood, Mental Health, and Functioning",
            items: metrics
        ))

        let symptomLimit = report.type == .psychiatry ? 5 : (report.type == .primaryCare ? 8 : 6)
        sections.append(ReportPDFSection(title: "Most Frequent Symptoms", items: report.symptoms.prefix(symptomLimit).map {
            ReportPDFItem(
                title: $0.name,
                detail: "\($0.category) | \(dayText($0.daysReported)) | average severity \(averageText($0.severity))"
            )
        }))

        let health = report.type == .primaryCare
            ? report.healthKitSummaries.filter { $0.section != "Mental Health" }
            : report.healthKitSummaries
        sections.append(ReportPDFSection(title: "Apple Health Summaries", items: health.map {
            ReportPDFItem(title: $0.label, detail: $0.value)
        }))

        let medicationEvents = report.notableEvents.filter { $0.category == "Medication" }
        sections.append(ReportPDFSection(title: "Medication Events", items: medicationEvents.prefix(8).map(eventItem)))
        sections.append(ReportPDFSection(title: "Patient-Marked Observations", items: report.patientMarkedObservations.prefix(8).map {
            ReportPDFItem(
                title: "\($0.date.formatted(date: .abbreviated, time: .omitted)) | \($0.source)",
                detail: $0.text
            )
        }))

        if !journalExcerpts.isEmpty {
            sections.append(ReportPDFSection(title: "Journal Excerpts", items: journalExcerpts))
        }
        if includeLifeEvents {
            sections.append(ReportPDFSection(
                title: "Life Events",
                items: report.notableEvents.filter { $0.category == "Life Event" }.prefix(8).map(eventItem)
            ))
        }
        if includeDetailedAppendix {
            var appendix = report.symptoms.map {
                ReportPDFItem(
                    title: $0.name,
                    detail: "\(dayText($0.daysReported)) | n=\($0.severity.count) | severity range \(rangeText($0.severity))"
                )
            }
            appendix += report.notableEvents.map(eventItem)
            sections.append(ReportPDFSection(title: "Detailed Appendix", items: appendix))
        }

        return ReportPDFDocument(
            title: report.type.title,
            dateRange: dateRange,
            sections: sections.filter { !$0.items.isEmpty }
        )
    }

    private static func summaryText(_ summary: NumericSummary) -> String {
        guard let mean = summary.mean else { return "No data" }
        return "\(mean.formatted(.number.precision(.fractionLength(1)))) average | \(summary.count) entries"
    }
    private static func averageText(_ summary: NumericSummary) -> String {
        summary.mean?.formatted(.number.precision(.fractionLength(1))) ?? "not available"
    }
    private static func rangeText(_ summary: NumericSummary) -> String {
        guard let minimum = summary.minimum, let maximum = summary.maximum else { return "not available" }
        return "\(minimum.formatted(.number.precision(.fractionLength(0...1))))-\(maximum.formatted(.number.precision(.fractionLength(0...1))))"
    }
    private static func dayText(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }
    private static func eventItem(_ event: ReportEvent) -> ReportPDFItem {
        ReportPDFItem(
            title: "\(event.date.formatted(date: .abbreviated, time: .shortened)) | \(event.title)",
            detail: event.detail
        )
    }
}

@MainActor
enum ReportPDFExporter {
    private static let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let textBounds = CGRect(x: 54, y: 100, width: 504, height: 620)

    static func generate(
        _ document: ReportPDFDocument,
        store: TemporaryShareExportStore = TemporaryShareExportStore()
    ) throws -> TemporaryShareExport {
        let content = attributedContent(document.sections)
        let framesetter = CTFramesetterCreateWithAttributedString(content)
        let pageRanges = ranges(for: framesetter, length: content.length)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: document.title,
            kCGPDFContextCreator as String: "Personal Health Journal"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageBounds, format: format)
        let data = renderer.pdfData { context in
            for (index, range) in pageRanges.enumerated() {
                context.beginPage()
                drawHeader(document: document, page: index + 1, pageCount: pageRanges.count)
                draw(content: content, framesetter: framesetter, range: range, in: context.cgContext)
            }
        }

        let safeTitle = document.title.replacingOccurrences(of: " ", with: "-")
        let filename = "\(safeTitle)-\(Date.now.formatted(.iso8601.year().month().day())).pdf"
        return try store.write(data, filename: filename)
    }

    private static func attributedContent(_ sections: [ReportPDFSection]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let sectionStyle = NSMutableParagraphStyle()
        sectionStyle.paragraphSpacingBefore = 12
        sectionStyle.paragraphSpacing = 5
        let itemStyle = NSMutableParagraphStyle()
        itemStyle.paragraphSpacing = 3
        itemStyle.lineSpacing = 1.5
        let detailStyle = NSMutableParagraphStyle()
        detailStyle.paragraphSpacing = 7
        detailStyle.lineSpacing = 1.5

        for section in sections {
            result.append(NSAttributedString(
                string: "\(section.title.uppercased())\n",
                attributes: [.font: UIFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: UIColor.systemTeal, .paragraphStyle: sectionStyle]
            ))
            for item in section.items {
                result.append(NSAttributedString(
                    string: "\(item.title)\n",
                    attributes: [.font: UIFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: UIColor.black, .paragraphStyle: itemStyle]
                ))
                if let detail = item.detail, !detail.isEmpty {
                    result.append(NSAttributedString(
                        string: "\(detail)\n",
                        attributes: [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.darkGray, .paragraphStyle: detailStyle]
                    ))
                }
            }
        }
        return result
    }

    private static func ranges(for framesetter: CTFramesetter, length: Int) -> [CFRange] {
        let path = CGPath(rect: CGRect(origin: .zero, size: textBounds.size), transform: nil)
        var ranges: [CFRange] = []
        var location = 0
        while location < length {
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { break }
            ranges.append(visible)
            location += visible.length
        }
        return ranges.isEmpty ? [CFRange(location: 0, length: 0)] : ranges
    }

    private static func drawHeader(document: ReportPDFDocument, page: Int, pageCount: Int) {
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 18, weight: .bold), .foregroundColor: UIColor.black
        ]
        document.title.draw(at: CGPoint(x: 54, y: 38), withAttributes: titleAttributes)
        let meta = "\(document.dateRange)    Page \(page) of \(pageCount)"
        meta.draw(at: CGPoint(x: 54, y: 66), withAttributes: [
            .font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.darkGray
        ])
        UIColor.separator.setStroke()
        let line = UIBezierPath()
        line.move(to: CGPoint(x: 54, y: 88))
        line.addLine(to: CGPoint(x: 558, y: 88))
        line.stroke()
    }

    private static func draw(
        content: NSAttributedString,
        framesetter: CTFramesetter,
        range: CFRange,
        in context: CGContext
    ) {
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: textBounds.minX, y: textBounds.maxY)
        context.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: CGRect(origin: .zero, size: textBounds.size), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, range, path, nil)
        CTFrameDraw(frame, context)
        context.restoreGState()
    }
}

struct ReportPDFExportButton: View {
    let document: ReportPDFDocument
    @State private var sharedPDF: TemporaryShareExport?
    @State private var errorMessage: String?

    var body: some View {
        Button {
            do {
                sharedPDF = try ReportPDFExporter.generate(document)
            } catch {
                errorMessage = "The PDF could not be generated. Please try again."
            }
        } label: {
            Label("Generate PDF", systemImage: "square.and.arrow.up")
        }
        .sheet(item: $sharedPDF) { item in
            TemporaryShareActivityView(export: item)
        }
        .alert("PDF Export", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
