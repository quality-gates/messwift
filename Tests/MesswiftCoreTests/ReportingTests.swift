import Foundation
import MesswiftCore
import Testing

private func sampleReport() -> AnalysisReport {
    let violations: [Violation] = [
        Violation(
            rule: "ExitExpression",
            ruleSet: "Design Rules",
            priority: 1,
            description: "The function <run>() & \"exits\"\nwith 100% certainty.",
            externalInfoURL: "https://phpmd.org/rules/design.html#exitexpression",
            location: ViolationLocation(
                file: "Sources/App/a:b,c.swift",
                beginLine: 10,
                endLine: 12,
                packageName: "App"
            ),
            symbol: ViolationSymbol(functionName: "run")
        ),
        Violation(
            rule: "CouplingBetweenObjects",
            ruleSet: "Design Rules",
            priority: 2,
            description: "The class Service has CBO 14.",
            externalInfoURL: "https://phpmd.org/rules/design.html#couplingbetweenobjects",
            location: ViolationLocation(
                file: "Sources/App/Service.swift",
                beginLine: 5,
                endLine: 40,
                packageName: "App"
            ),
            symbol: ViolationSymbol(typeName: "Service", methodName: "execute")
        ),
        Violation(
            rule: "CyclomaticComplexity",
            ruleSet: "Code Size Rules",
            priority: 3,
            description: "Method 'handle' has CCN 12\u{0007}.",
            externalInfoURL: "#",
            location: ViolationLocation(
                file: "Sources/App/Service.swift",
                beginLine: 22,
                endLine: 38,
                packageName: "App"
            ),
            symbol: ViolationSymbol(typeName: "Service", methodName: "handle")
        ),
        Violation(
            rule: "CustomNoteRule",
            ruleSet: "Custom",
            priority: 4,
            description: "Informational note",
            externalInfoURL: "",
            location: ViolationLocation(
                file: "Sources/App/ZeroLine.swift",
                beginLine: 0,
                endLine: 0,
                packageName: ""
            )
        ),
    ]
    let errors = [
        ProcessingError(
            file: "Sources/App/Broken:file,1.swift",
            message: "1:5: unexpected <token>\nnear %end"
        ),
    ]
    return AnalysisReport(violations: violations, errors: errors)
}

@Test func reportFormatExposesAllNineFormats() {
    let expected = ["text", "xml", "json", "html", "ansi", "github", "gitlab", "checkstyle", "sarif"]
    #expect(ReportFormat.allNames == expected)
    #expect(ReportFormat.allCases.count == 9)
}

@Test func rendersTextAndANSIWithColumnAlignmentAndColors() throws {
    let report = AnalysisReport(
        violations: [
            Violation(
                rule: "Short",
                ruleSet: "Set",
                priority: 2,
                description: "First message",
                externalInfoURL: "",
                location: ViolationLocation(file: "a.swift", beginLine: 1, endLine: 1, packageName: "M")
            ),
            Violation(
                rule: "CyclomaticComplexity",
                ruleSet: "Code Size Rules",
                priority: 3,
                description: "Second message",
                externalInfoURL: "",
                location: ViolationLocation(file: "Sources/LongFile.swift", beginLine: 100, endLine: 120, packageName: "M")
            ),
        ],
        errors: [ProcessingError(file: "bad.swift", message: "syntax error")]
    )

    let textData = try ReportRenderer.render(report, format: .text)
    let text = try #require(String(data: textData, encoding: .utf8))
    let expectedText =
        "a.swift:1                   Short                 First message\n" +
        "Sources/LongFile.swift:100  CyclomaticComplexity  Second message\n" +
        "bad.swift\t-\tsyntax error\n"
    #expect(text == expectedText)
    #expect(!text.contains("\u{1B}["))

    let ansiData = try ReportRenderer.render(report, format: .ansi)
    let ansi = try #require(String(data: ansiData, encoding: .utf8))
    let expectedANSI =
        "a.swift:1                   \u{1B}[33mShort\u{1B}[0m                 \u{1B}[31mFirst message\u{1B}[0m\n" +
        "Sources/LongFile.swift:100  \u{1B}[33mCyclomaticComplexity\u{1B}[0m  \u{1B}[31mSecond message\u{1B}[0m\n" +
        "bad.swift\t-\tsyntax error\n"
    #expect(ansi == expectedANSI)
}

@Test func rendersPMDXMLWithEscapingGroupingAndValidRoundTrip() throws {
    let report = sampleReport()
    let data = try ReportRenderer.render(report, format: .xml, timestamp: "2026-01-02T03:04:05Z")
    let xml = try #require(String(data: data, encoding: .utf8))

    #expect(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\" ?>\n"))
    #expect(xml.contains("tool=\"messwift\""))
    #expect(xml.contains("timestamp=\"2026-01-02T03:04:05Z\""))
    #expect(xml.contains("&lt;run&gt;() &amp; &quot;exits&quot;"))
    #expect(xml.contains("Method &#039;handle&#039; has CCN 12."))
    #expect(!xml.contains("\u{0007}"))
    #expect(!xml.contains("package=\"\""))
    #expect(!xml.contains("externalInfoUrl=\"\""))

    let root = try XMLTreeParser.parse(data: data)
    #expect(root.name == "pmd")
    #expect(root.attributes["tool"] == "messwift")
    #expect(root.attributes["version"] == MesswiftVersion.current)

    let files = root.children.filter { $0.name == "file" }
    #expect(files.count == 3)
    #expect(files[0].attributes["name"] == "Sources/App/a:b,c.swift")
    #expect(files[0].children[0].attributes["function"] == "run")
    #expect(files[0].children[0].attributes["class"] == nil)

    #expect(files[1].attributes["name"] == "Sources/App/Service.swift")
    #expect(files[1].children.count == 2)
    #expect(files[1].children[0].attributes["class"] == "Service")
    #expect(files[1].children[0].attributes["method"] == "execute")

    let errors = root.children.filter { $0.name == "error" }
    #expect(errors.count == 1)
    #expect(errors[0].attributes["filename"] == "Sources/App/Broken:file,1.swift")
}

@Test func rendersJSONMatchingPHPMDSchemaAndOmitsEmptyErrors() throws {
    let report = sampleReport()
    let data = try ReportRenderer.render(report, format: .json, timestamp: "2026-01-02T03:04:05Z")
    let raw = try #require(String(data: data, encoding: .utf8))
    #expect(!raw.contains(#"\/"#))
    #expect(raw.contains("<run>()"))

    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["version"] as? String == MesswiftVersion.current)
    #expect(json["package"] as? String == "messwift")
    #expect(json["timestamp"] as? String == "2026-01-02T03:04:05Z")

    let files = try #require(json["files"] as? [[String: Any]])
    #expect(files.count == 3)
    let serviceFile = try #require(files.first { ($0["file"] as? String) == "Sources/App/Service.swift" })
    let serviceViolations = try #require(serviceFile["violations"] as? [[String: Any]])
    #expect(serviceViolations.count == 2)
    #expect(serviceViolations[0]["beginLine"] as? Int == 5)
    #expect(serviceViolations[0]["endLine"] as? Int == 40)
    #expect(serviceViolations[0]["package"] as? String == "App")
    #expect(serviceViolations[0]["class"] as? String == "Service")
    #expect(serviceViolations[0]["method"] as? String == "execute")
    #expect(serviceViolations[0]["rule"] as? String == "CouplingBetweenObjects")
    #expect(serviceViolations[0]["ruleSet"] as? String == "Design Rules")
    #expect(serviceViolations[0]["priority"] as? Int == 2)
    #expect(serviceViolations[0]["externalInfoUrl"] as? String == "https://phpmd.org/rules/design.html#couplingbetweenobjects")

    let errors = try #require(json["errors"] as? [[String: Any]])
    #expect(errors.count == 1)
    #expect(errors[0]["fileName"] as? String == "Sources/App/Broken:file,1.swift")

    let cleanData = try ReportRenderer.render(AnalysisReport(), format: .json, timestamp: "2026-01-02T03:04:05Z")
    let cleanJSON = try #require(try JSONSerialization.jsonObject(with: cleanData) as? [String: Any])
    #expect(cleanJSON["errors"] == nil)
    #expect((cleanJSON["files"] as? [Any])?.isEmpty == true)
}

@Test func rendersHTMLGitHubAndCheckstyleFormats() throws {
    let report = sampleReport()

    let htmlData = try ReportRenderer.render(report, format: .html)
    let html = try #require(String(data: htmlData, encoding: .utf8))
    #expect(html.hasPrefix("<!DOCTYPE html>\n"))
    #expect(html.contains("<title>messwift report</title>"))
    #expect(html.contains("<h1>messwift report</h1>"))
    #expect(html.contains("<h2>Sources/App/Service.swift</h2>"))
    #expect(html.contains("&lt;run&gt;() &amp; &quot;exits&quot;"))
    #expect(html.contains("<p>Sources/App/Broken:file,1.swift: 1:5: unexpected &lt;token&gt;\nnear %end</p>"))

    let githubData = try ReportRenderer.render(report, format: .github)
    let github = try #require(String(data: githubData, encoding: .utf8))
    #expect(github.contains("::warning file=Sources/App/a%3Ab%2Cc.swift,line=10,col=1::The function <run>() & \"exits\"%0Awith 100%25 certainty. (ExitExpression)\n"))
    #expect(github.contains("::error file=Sources/App/Broken%3Afile%2C1.swift::1:5: unexpected <token>%0Anear %25end\n"))

    let checkstyleData = try ReportRenderer.render(report, format: .checkstyle)
    let checkstyleRoot = try XMLTreeParser.parse(data: checkstyleData)
    #expect(checkstyleRoot.name == "checkstyle")
    #expect(checkstyleRoot.attributes["version"] == MesswiftVersion.current)

    let csFiles = checkstyleRoot.children.filter { $0.name == "file" }
    #expect(csFiles.count == 4)
    #expect(csFiles[0].children[0].attributes["severity"] == "error")
    #expect(csFiles[1].children[0].attributes["severity"] == "error")
    #expect(csFiles[1].children[1].attributes["severity"] == "warning")
    #expect(csFiles[1].children[1].attributes["source"] == "Code Size Rules/CyclomaticComplexity")
    #expect(csFiles[2].children[0].attributes["severity"] == "info")
    #expect(csFiles[3].children[0].attributes["source"] == "messwift/parse-error")
    #expect(csFiles[3].children[0].attributes["line"] == "0")
}

@Test func rendersGitLabCodeQualityWithDeterministicFingerprintsAndSeverities() throws {
    let report = sampleReport()
    let data1 = try ReportRenderer.render(report, format: .gitlab)
    let data2 = try ReportRenderer.render(report, format: .gitlab)
    #expect(data1 == data2)

    let items = try #require(try JSONSerialization.jsonObject(with: data1) as? [[String: Any]])
    #expect(items.count == 5)
    #expect(items.map { $0["severity"] as? String } == ["critical", "major", "minor", "info", "blocker"])
    #expect(items[0]["type"] as? String == "issue")
    #expect(items[0]["check_name"] as? String == "ExitExpression")
    #expect(items[4]["check_name"] as? String == "parse-error")

    let fingerprint = try #require(items[0]["fingerprint"] as? String)
    #expect(fingerprint.count == 16)
    #expect(fingerprint.allSatisfy { $0.isHexDigit })

    let location = try #require(items[1]["location"] as? [String: Any])
    #expect(location["path"] as? String == "Sources/App/Service.swift")
    let lines = try #require(location["lines"] as? [String: Any])
    #expect(lines["begin"] as? Int == 5)
}

@Test func rendersSARIF210WithValidatedHelpURIAndRegions() throws {
    let report = sampleReport()
    let data = try ReportRenderer.render(report, format: .sarif)
    let doc = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

    #expect(doc["$schema"] as? String == "https://json.schemastore.org/sarif-2.1.0.json")
    #expect(doc["version"] as? String == "2.1.0")

    let runs = try #require(doc["runs"] as? [[String: Any]])
    #expect(runs.count == 1)
    let tool = try #require(runs[0]["tool"] as? [String: Any])
    let driver = try #require(tool["driver"] as? [String: Any])
    #expect(driver["name"] as? String == "messwift")
    #expect(driver["version"] as? String == MesswiftVersion.current)

    let rules = try #require(driver["rules"] as? [[String: Any]])
    #expect(rules.count == 4)
    #expect(rules[0]["id"] as? String == "ExitExpression")
    #expect(rules[0]["helpUri"] as? String == "https://phpmd.org/rules/design.html#exitexpression")
    #expect(rules[2]["id"] as? String == "CyclomaticComplexity")
    #expect(rules[2]["helpUri"] == nil)
    #expect(rules[3]["helpUri"] == nil)

    let results = try #require(runs[0]["results"] as? [[String: Any]])
    #expect(results.count == 5)
    #expect(results.map { $0["level"] as? String } == ["error", "warning", "warning", "note", "error"])
    #expect(results[0]["ruleId"] as? String == "ExitExpression")

    let firstLocations = try #require(results[0]["locations"] as? [[String: Any]])
    let firstPhys = try #require(firstLocations[0]["physicalLocation"] as? [String: Any])
    let firstRegion = try #require(firstPhys["region"] as? [String: Any])
    #expect(firstRegion["startLine"] as? Int == 10)
    #expect(firstRegion["endLine"] as? Int == 12)

    let zeroLineLocations = try #require(results[3]["locations"] as? [[String: Any]])
    let zeroLinePhys = try #require(zeroLineLocations[0]["physicalLocation"] as? [String: Any])
    #expect(zeroLinePhys["region"] == nil)

    let errorLocations = try #require(results[4]["locations"] as? [[String: Any]])
    let errorPhys = try #require(errorLocations[0]["physicalLocation"] as? [String: Any])
    #expect(errorPhys["region"] == nil)

    let emptyData = try ReportRenderer.render(AnalysisReport(), format: .sarif)
    let emptyDoc = try #require(try JSONSerialization.jsonObject(with: emptyData) as? [String: Any])
    let emptyRun = try #require((emptyDoc["runs"] as? [[String: Any]])?.first)
    let emptyDriver = try #require((emptyRun["tool"] as? [String: Any])?["driver"] as? [String: Any])
    #expect((emptyDriver["rules"] as? [Any])?.isEmpty == true)
    #expect((emptyRun["results"] as? [Any])?.isEmpty == true)
}

@Test func sarifEncodesArtifactURIsAndGitLabNormalizesDotSlashFingerprints() throws {
    let specialReport = AnalysisReport(
        violations: [
            Violation(
                rule: "DevelopmentCodeFragment",
                ruleSet: "Design Rules",
                priority: 2,
                description: "Avoid print().",
                externalInfoURL: "",
                location: ViolationLocation(
                    file: "Sources/My App/Issue #1?v=100%.swift",
                    beginLine: 3,
                    endLine: 3,
                    packageName: "App"
                )
            ),
        ],
        errors: [
            ProcessingError(
                file: "Sources/Broken Dir/File #2.swift",
                message: "unexpected token"
            ),
        ]
    )

    let sarifData = try ReportRenderer.render(specialReport, format: .sarif)
    let sarifDoc = try #require(try JSONSerialization.jsonObject(with: sarifData) as? [String: Any])
    let runs = try #require(sarifDoc["runs"] as? [[String: Any]])
    let results = try #require(runs[0]["results"] as? [[String: Any]])

    let violationURI = try #require(
        (((results[0]["locations"] as? [[String: Any]])?.first?["physicalLocation"] as? [String: Any])?["artifactLocation"] as? [String: Any])?["uri"] as? String
    )
    #expect(violationURI == "Sources/My%20App/Issue%20%231%3Fv=100%25.swift")
    #expect(URL(string: violationURI) != nil)

    let errorURI = try #require(
        (((results[1]["locations"] as? [[String: Any]])?.first?["physicalLocation"] as? [String: Any])?["artifactLocation"] as? [String: Any])?["uri"] as? String
    )
    #expect(errorURI == "Sources/Broken%20Dir/File%20%232.swift")
    #expect(URL(string: errorURI) != nil)

    let plainReport = AnalysisReport(
        violations: [
            Violation(
                rule: "DevelopmentCodeFragment",
                ruleSet: "Design Rules",
                priority: 2,
                description: "Avoid print().",
                externalInfoURL: "",
                location: ViolationLocation(
                    file: "Sources/Foo.swift",
                    beginLine: 7,
                    endLine: 7,
                    packageName: "App"
                )
            ),
        ],
        errors: [
            ProcessingError(file: "Sources/Broken.swift", message: "syntax error"),
        ]
    )
    let dotSlashReport = AnalysisReport(
        violations: [
            Violation(
                rule: "DevelopmentCodeFragment",
                ruleSet: "Design Rules",
                priority: 2,
                description: "Avoid print().",
                externalInfoURL: "",
                location: ViolationLocation(
                    file: "./Sources/Foo.swift",
                    beginLine: 7,
                    endLine: 7,
                    packageName: "App"
                )
            ),
        ],
        errors: [
            ProcessingError(file: "././Sources/Broken.swift", message: "syntax error"),
        ]
    )

    let plainItems = try #require(
        try JSONSerialization.jsonObject(with: ReportRenderer.render(plainReport, format: .gitlab)) as? [[String: Any]]
    )
    let dotSlashItems = try #require(
        try JSONSerialization.jsonObject(with: ReportRenderer.render(dotSlashReport, format: .gitlab)) as? [[String: Any]]
    )
    #expect(plainItems[0]["fingerprint"] as? String == dotSlashItems[0]["fingerprint"] as? String)
    #expect(plainItems[1]["fingerprint"] as? String == dotSlashItems[1]["fingerprint"] as? String)
}
