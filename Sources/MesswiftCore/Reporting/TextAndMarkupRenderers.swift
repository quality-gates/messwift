import Foundation

enum TextAndGitHubRenderer {
    private struct Row {
        let location: String
        let rule: String
        let description: String
    }

    private static let columnSpacing = 2

    static func renderText(_ report: AnalysisReport, colored: Bool) -> Data {
        let rows = report.violations.map { violation in
            Row(
                location: "\(violation.file):\(violation.beginLine)",
                rule: violation.rule,
                description: violation.description
            )
        }
        let longestLocation = rows.map(\.location.count).max() ?? 0
        let longestRule = rows.map(\.rule.count).max() ?? 0

        var output = ""
        for row in rows {
            let locPad = String(repeating: " ", count: longestLocation + columnSpacing - row.location.count)
            let rulePad = String(repeating: " ", count: longestRule + columnSpacing - row.rule.count)
            output.append(row.location)
            output.append(locPad)
            output.append(styled(row.rule, code: "33", colored: colored))
            output.append(rulePad)
            output.append(styled(row.description, code: "31", colored: colored))
            output.append("\n")
        }
        for error in report.errors {
            output.append("\(error.file)\t-\t\(error.message)\n")
        }
        return Data(output.utf8)
    }

    static func renderGitHub(_ report: AnalysisReport) -> Data {
        var output = ""
        for violation in report.violations {
            let file = MarkupEscaping.githubEscapeProperty(violation.file)
            let message = MarkupEscaping.githubEscape(violation.description)
            let rule = MarkupEscaping.githubEscape(violation.rule)
            output.append("::warning file=\(file),line=\(violation.beginLine),col=1::\(message) (\(rule))\n")
        }
        for error in report.errors {
            let file = MarkupEscaping.githubEscapeProperty(error.file)
            let message = MarkupEscaping.githubEscape(error.message)
            output.append("::error file=\(file)::\(message)\n")
        }
        return Data(output.utf8)
    }

    private static func styled(_ text: String, code: String, colored: Bool) -> String {
        guard colored else { return text }
        return "\u{1B}[\(code)m\(text)\u{1B}[0m"
    }
}

enum XMLAndHTMLRenderer {
    static func renderXML(_ report: AnalysisReport, timestamp: String) -> Data {
        var output = "<?xml version=\"1.0\" encoding=\"UTF-8\" ?>\n"
        let escapedTimestamp = MarkupEscaping.xmlEscape(timestamp)
        output.append("<pmd version=\"\(MesswiftVersion.current)\" tool=\"messwift\" timestamp=\"\(escapedTimestamp)\">\n")

        for group in MarkupEscaping.groupConsecutiveByFile(report.violations) {
            appendXMLFileGroup(group, to: &output)
        }
        for error in report.errors {
            let file = MarkupEscaping.xmlEscape(error.file)
            let msg = MarkupEscaping.xmlEscape(error.message)
            output.append("  <error filename=\"\(file)\" msg=\"\(msg)\" />\n")
        }
        output.append("</pmd>\n")
        return Data(output.utf8)
    }

    static func renderHTML(_ report: AnalysisReport) -> Data {
        var output = "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>messwift report</title></head><body>\n"
        output.append("<h1>messwift report</h1>\n")

        for group in MarkupEscaping.groupConsecutiveByFile(report.violations) {
            appendHTMLFileGroup(group, to: &output)
        }
        for error in report.errors {
            let file = MarkupEscaping.htmlEscape(error.file)
            let msg = MarkupEscaping.htmlEscape(error.message)
            output.append("<p>\(file): \(msg)</p>\n")
        }
        output.append("</body></html>\n")
        return Data(output.utf8)
    }

    static func renderCheckstyle(_ report: AnalysisReport) -> Data {
        var output = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        output.append("<checkstyle version=\"\(MesswiftVersion.current)\">\n")

        for group in MarkupEscaping.groupConsecutiveByFile(report.violations) {
            appendCheckstyleFileGroup(group, to: &output)
        }
        for error in report.errors {
            let file = MarkupEscaping.xmlEscape(error.file)
            let msg = MarkupEscaping.xmlEscape(error.message)
            output.append("  <file name=\"\(file)\">\n")
            output.append("    <error line=\"0\" column=\"1\" severity=\"error\" message=\"\(msg)\" source=\"messwift/parse-error\"/>\n")
            output.append("  </file>\n")
        }
        output.append("</checkstyle>\n")
        return Data(output.utf8)
    }

    private static func appendXMLFileGroup(_ group: FileViolationGroup, to output: inout String) {
        let wrapped = !group.file.isEmpty
        if wrapped {
            output.append("  <file name=\"\(MarkupEscaping.xmlEscape(group.file))\">\n")
        }
        for violation in group.violations {
            appendXMLViolation(violation, to: &output)
        }
        if wrapped {
            output.append("  </file>\n")
        }
    }

    private static func appendXMLViolation(_ violation: Violation, to output: inout String) {
        output.append("    <violation")
        output.append(" beginline=\"\(violation.beginLine)\"")
        output.append(" endline=\"\(violation.endLine)\"")
        output.append(" rule=\"\(MarkupEscaping.xmlEscape(violation.rule))\"")
        output.append(" ruleset=\"\(MarkupEscaping.xmlEscape(violation.ruleSet))\"")
        appendOptionalXMLAttr("package", value: violation.packageName, to: &output)
        appendOptionalXMLAttr("externalInfoUrl", value: violation.externalInfoURL, to: &output)
        appendOptionalXMLAttr("function", value: violation.functionName, to: &output)
        appendOptionalXMLAttr("class", value: violation.typeName, to: &output)
        appendOptionalXMLAttr("method", value: violation.methodName, to: &output)
        output.append(" priority=\"\(violation.priority)\">\n")
        output.append("      \(MarkupEscaping.xmlEscape(violation.description))\n")
        output.append("    </violation>\n")
    }

    private static func appendOptionalXMLAttr(_ name: String, value: String, to output: inout String) {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        output.append(" \(name)=\"\(MarkupEscaping.xmlEscape(value))\"")
    }

    private static func appendHTMLFileGroup(_ group: FileViolationGroup, to output: inout String) {
        let wrapped = !group.file.isEmpty
        if wrapped {
            output.append("<h2>\(MarkupEscaping.htmlEscape(group.file))</h2>\n")
            output.append("<table border=\"1\" cellspacing=\"0\" cellpadding=\"3\">\n")
            output.append("<tr><th>Line</th><th>Rule</th><th>Description</th></tr>\n")
        }
        for violation in group.violations {
            let rule = MarkupEscaping.htmlEscape(violation.rule)
            let desc = MarkupEscaping.htmlEscape(violation.description)
            output.append("<tr><td>\(violation.beginLine)</td><td>\(rule)</td><td>\(desc)</td></tr>\n")
        }
        if wrapped {
            output.append("</table>\n")
        }
    }

    private static func appendCheckstyleFileGroup(_ group: FileViolationGroup, to output: inout String) {
        let wrapped = !group.file.isEmpty
        if wrapped {
            output.append("  <file name=\"\(MarkupEscaping.xmlEscape(group.file))\">\n")
        }
        for violation in group.violations {
            let severity = MarkupEscaping.checkstyleSeverity(priority: violation.priority)
            let message = MarkupEscaping.xmlEscape(violation.description)
            let source = MarkupEscaping.xmlEscape("\(violation.ruleSet)/\(violation.rule)")
            output.append("    <error line=\"\(violation.beginLine)\" column=\"1\" severity=\"\(severity)\" message=\"\(message)\" source=\"\(source)\"/>\n")
        }
        if wrapped {
            output.append("  </file>\n")
        }
    }
}
