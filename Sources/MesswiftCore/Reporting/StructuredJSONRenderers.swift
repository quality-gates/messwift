import Foundation

enum StructuredJSONRenderers {
    static func renderJSON(_ report: AnalysisReport, timestamp: String) throws -> Data {
        let files = MarkupEscaping.groupAllByFile(report.violations).map { group in
            JSONFilePayload(
                file: group.file,
                violations: group.violations.map(JSONViolationPayload.init)
            )
        }
        let errors: [JSONErrorPayload]? = report.errors.isEmpty
            ? nil
            : report.errors.map { JSONErrorPayload(fileName: $0.file, message: $0.message) }
        let payload = JSONReportPayload(
            version: MesswiftVersion.current,
            package: "messwift",
            timestamp: timestamp,
            files: files,
            errors: errors
        )
        return try encodePrettyJSON(payload)
    }

    static func renderGitLab(_ report: AnalysisReport) throws -> Data {
        var issues: [GitLabIssuePayload] = report.violations.map { violation in
            let normalizedFile = MarkupEscaping.normalizedPath(violation.file)
            let seed = "\(normalizedFile):\(violation.beginLine):\(violation.rule):\(violation.description)"
            return GitLabIssuePayload(
                type: "issue",
                checkName: violation.rule,
                description: violation.description,
                fingerprint: MarkupEscaping.fingerprint(seed),
                severity: MarkupEscaping.gitlabSeverity(priority: violation.priority),
                location: GitLabLocationPayload(
                    path: violation.file,
                    lines: GitLabLinesPayload(begin: violation.beginLine)
                )
            )
        }
        for error in report.errors {
            let normalizedFile = MarkupEscaping.normalizedPath(error.file)
            let seed = "\(normalizedFile):\(error.message)"
            issues.append(
                GitLabIssuePayload(
                    type: "issue",
                    checkName: "parse-error",
                    description: error.message,
                    fingerprint: MarkupEscaping.fingerprint(seed),
                    severity: "blocker",
                    location: GitLabLocationPayload(
                        path: error.file,
                        lines: GitLabLinesPayload(begin: 0)
                    )
                )
            )
        }
        return try encodePrettyJSON(issues)
    }

    private static func encodePrettyJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }
}

private struct JSONReportPayload: Encodable {
    let version: String
    let package: String
    let timestamp: String
    let files: [JSONFilePayload]
    let errors: [JSONErrorPayload]?
}

private struct JSONFilePayload: Encodable {
    let file: String
    let violations: [JSONViolationPayload]
}

private struct JSONViolationPayload: Encodable {
    let beginLine: Int
    let endLine: Int
    let package: String
    let function: String
    let className: String
    let method: String
    let description: String
    let rule: String
    let ruleSet: String
    let externalInfoUrl: String
    let priority: Int

    enum CodingKeys: String, CodingKey {
        case beginLine
        case endLine
        case package
        case function
        case className = "class"
        case method
        case description
        case rule
        case ruleSet
        case externalInfoUrl
        case priority
    }

    init(violation: Violation) {
        self.beginLine = violation.beginLine
        self.endLine = violation.endLine
        self.package = violation.packageName
        self.function = violation.functionName
        self.className = violation.typeName
        self.method = violation.methodName
        self.description = violation.description
        self.rule = violation.rule
        self.ruleSet = violation.ruleSet
        self.externalInfoUrl = violation.externalInfoURL
        self.priority = violation.priority
    }
}

private struct JSONErrorPayload: Encodable {
    let fileName: String
    let message: String
}

private struct GitLabIssuePayload: Encodable {
    let type: String
    let checkName: String
    let description: String
    let fingerprint: String
    let severity: String
    let location: GitLabLocationPayload

    enum CodingKeys: String, CodingKey {
        case type
        case checkName = "check_name"
        case description
        case fingerprint
        case severity
        case location
    }
}

private struct GitLabLocationPayload: Encodable {
    let path: String
    let lines: GitLabLinesPayload
}

private struct GitLabLinesPayload: Encodable {
    let begin: Int
}
