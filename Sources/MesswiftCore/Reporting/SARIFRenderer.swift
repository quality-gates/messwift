import Foundation

enum SARIFRenderer {
    private static let schemaURI = "https://json.schemastore.org/sarif-2.1.0.json"
    private static let sarifVersion = "2.1.0"
    private static let forbiddenURIChars: Set<Character> = [" ", "\t", "\r", "\n"]
    private static let uriPathAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~!$&'()*+,;=@/"
    )

    static func render(_ report: AnalysisReport) throws -> Data {
        let rules = buildRules(from: report.violations)
        let violationResults = report.violations.map(buildViolationResult)
        let errorResults = report.errors.map(buildErrorResult)
        let driver = SARIFDriver(
            name: "messwift",
            version: MesswiftVersion.current,
            rules: rules
        )
        let document = SARIFDocument(
            schema: schemaURI,
            version: sarifVersion,
            runs: [
                SARIFRun(
                    tool: SARIFTool(driver: driver),
                    results: violationResults + errorResults
                ),
            ]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        var data = try encoder.encode(document)
        data.append(0x0A)
        return data
    }

    private static func buildRules(from violations: [Violation]) -> [SARIFDriverRule] {
        var seen: Set<String> = []
        var rules: [SARIFDriverRule] = []
        for violation in violations {
            guard seen.insert(violation.rule).inserted else { continue }
            let catalogDesc = RuleCatalog.entry(named: violation.rule)?
                .descriptor
                .description
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            rules.append(
                SARIFDriverRule(
                    id: violation.rule,
                    name: violation.rule,
                    helpUri: validatedHelpURI(violation.externalInfoURL),
                    shortDescription: SARIFMessage(text: catalogDesc)
                )
            )
        }
        return rules
    }

    private static func buildViolationResult(_ violation: Violation) -> SARIFResult {
        let region: SARIFRegion? = violation.beginLine > 0
            ? SARIFRegion(startLine: violation.beginLine, endLine: max(violation.beginLine, violation.endLine))
            : nil
        let location = SARIFLocation(
            physicalLocation: SARIFPhysicalLocation(
                artifactLocation: SARIFArtifactLocation(uri: encodeArtifactURI(violation.file)),
                region: region
            )
        )
        return SARIFResult(
            ruleId: violation.rule,
            level: MarkupEscaping.sarifLevel(priority: violation.priority),
            message: SARIFMessage(text: violation.description),
            locations: [location]
        )
    }

    private static func buildErrorResult(_ error: ProcessingError) -> SARIFResult {
        let location = SARIFLocation(
            physicalLocation: SARIFPhysicalLocation(
                artifactLocation: SARIFArtifactLocation(uri: encodeArtifactURI(error.file)),
                region: nil
            )
        )
        return SARIFResult(
            ruleId: "",
            level: "error",
            message: SARIFMessage(text: error.message),
            locations: [location]
        )
    }

    static func encodeArtifactURI(_ path: String) -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        return normalized.addingPercentEncoding(withAllowedCharacters: uriPathAllowed) ?? normalized
    }

    static func validatedHelpURI(_ raw: String) -> String? {
        guard !raw.isEmpty, !raw.contains(where: forbiddenURIChars.contains) else {
            return nil
        }
        guard let url = URL(string: raw),
              let scheme = url.scheme, !scheme.isEmpty,
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return raw
    }
}

private struct SARIFDocument: Encodable {
    let schema: String
    let version: String
    let runs: [SARIFRun]

    enum CodingKeys: String, CodingKey {
        case schema = "$schema"
        case version
        case runs
    }
}

private struct SARIFRun: Encodable {
    let tool: SARIFTool
    let results: [SARIFResult]
}

private struct SARIFTool: Encodable {
    let driver: SARIFDriver
}

private struct SARIFDriver: Encodable {
    let name: String
    let version: String
    let rules: [SARIFDriverRule]
}

private struct SARIFDriverRule: Encodable {
    let id: String
    let name: String
    let helpUri: String?
    let shortDescription: SARIFMessage
}

private struct SARIFResult: Encodable {
    let ruleId: String
    let level: String
    let message: SARIFMessage
    let locations: [SARIFLocation]
}

private struct SARIFMessage: Encodable {
    let text: String
}

private struct SARIFLocation: Encodable {
    let physicalLocation: SARIFPhysicalLocation
}

private struct SARIFPhysicalLocation: Encodable {
    let artifactLocation: SARIFArtifactLocation
    let region: SARIFRegion?
}

private struct SARIFArtifactLocation: Encodable {
    let uri: String
}

private struct SARIFRegion: Encodable {
    let startLine: Int
    let endLine: Int
}
