import Foundation

public enum ReportFormat: String, CaseIterable, Sendable {
    case text
    case xml
    case json
    case html
    case ansi
    case github
    case gitlab
    case checkstyle
    case sarif

    public static var allNames: [String] {
        allCases.map(\.rawValue)
    }
}

public enum ReportRenderer {
    private static let handlers: [ReportFormat: @Sendable (AnalysisReport, String) throws -> Data] = [
        .text: { report, _ in TextAndGitHubRenderer.renderText(report, colored: false) },
        .ansi: { report, _ in TextAndGitHubRenderer.renderText(report, colored: true) },
        .xml: { report, timestamp in XMLAndHTMLRenderer.renderXML(report, timestamp: timestamp) },
        .html: { report, _ in XMLAndHTMLRenderer.renderHTML(report) },
        .github: { report, _ in TextAndGitHubRenderer.renderGitHub(report) },
        .checkstyle: { report, _ in XMLAndHTMLRenderer.renderCheckstyle(report) },
        .json: { report, timestamp in try StructuredJSONRenderers.renderJSON(report, timestamp: timestamp) },
        .gitlab: { report, _ in try StructuredJSONRenderers.renderGitLab(report) },
        .sarif: { report, _ in try SARIFRenderer.render(report) },
    ]

    public static func render(
        _ report: AnalysisReport,
        format: ReportFormat,
        timestamp: String = iso8601Now()
    ) throws -> Data {
        guard let handler = handlers[format] else {
            return Data()
        }
        return try handler(report, timestamp)
    }

    public static func iso8601Now() -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: Date())
    }
}
