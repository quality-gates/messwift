import Foundation
import MesswiftCore
import Testing

private func goldenDirectory() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("TestData/golden", isDirectory: true)
}

private func canonicalCharacterizationReport() -> AnalysisReport {
    let violations: [Violation] = [
        Violation(
            rule: "ExitExpression",
            ruleSet: "Design Rules",
            priority: 1,
            description: "The function <run>() & \"exits\"\nwith 100% certainty.",
            externalInfoURL: "https://phpmd.org/rules/design.html#exitexpression",
            location: ViolationLocation(
                file: "Sources/App/a:b,c #1%20.swift",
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

private func assertMatchesGolden(actual: Data, fileName: String) throws {
    let url = goldenDirectory().appendingPathComponent(fileName)
    let actualText = try #require(String(data: actual, encoding: .utf8))
    if ProcessInfo.processInfo.environment["UPDATE_GOLDEN"] == "1" {
        try FileManager.default.createDirectory(at: goldenDirectory(), withIntermediateDirectories: true)
        try actual.write(to: url)
        return
    }
    let expectedData = try Data(contentsOf: url)
    let expectedText = try #require(String(data: expectedData, encoding: .utf8))
    #expect(actualText == expectedText, "Golden mismatch for \(fileName)")
}

@Test func allNineReportRenderersMatchGoldenSnapshotsByteForByte() throws {
    let report = canonicalCharacterizationReport()
    let timestamp = "2026-12-25T00:00:00Z"

    for format in ReportFormat.allCases {
        let rendered = try ReportRenderer.render(report, format: format, timestamp: timestamp)
        try assertMatchesGolden(actual: rendered, fileName: "\(format.rawValue).golden")
    }
}

@Test func endToEndAnalysisCorpusMatchesGoldenSnapshot() throws {
    let fixtureSource = """
    @propertyWrapper
    struct Box<T> {
        var wrappedValue: T
        var projectedValue: T { wrappedValue }
    }

    struct Dep01 {}; struct Dep02 {}; struct Dep03 {}; struct Dep04 {}; struct Dep05 {}
    struct Dep06 {}; struct Dep07 {}; struct Dep08 {}; struct Dep09 {}; struct Dep10 {}
    struct Dep11 {}; struct Dep12 {}; struct Dep13 {}; struct Dep14 {}

    enum HeavyPayload {
        case c01(Dep01); case c02(Dep02); case c03(Dep03); case c04(Dep04); case c05(Dep05)
        case c06(Dep06); case c07(Dep07); case c08(Dep08); case c09(Dep09); case c10(Dep10)
        case c11(Dep11); case c12(Dep12); case c13(Dep13); case c14(Dep14)
    }

    enum Token { case a(String), b(String) }

    struct CorpusType {
        @Box private var wrappedUsed = 0
        @Box private var wrappedDead = 1
        private let `default` = 2
        private let peerSecret: Int
        private func `return`() -> Int { self.default }
        private func peerHelper() -> Int { 3 }
        private func deadRecursive(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return deadRecursive(n - 1)
        }
        init(peerSecret: Int) { self.peerSecret = peerSecret }

        static func same(_ lhs: CorpusType, _ rhs: CorpusType) -> Bool {
            lhs.peerSecret == rhs.peerSecret && lhs.peerHelper() == rhs.peerHelper()
        }

        func print(_ s: String) { _ = s }

        func exercise(_ token: Token) -> Int {
            print("own method")
            (Swift.print)("global debug")
            switch token {
            case .a(let text):
                fallthrough
            case .b(let text):
                return text.count + $wrappedUsed + self.return()
            }
        }
    }

    func outerHost(_ used: Int) -> Int {
        func innerWorker(_ kept: Int, _ unusedInner: Int) -> Int {
            do {
                try risky()
            } catch {}
            return kept + used
        }
        return innerWorker(1, 2)
    }
    """

    let loaded = try RulesetLoader.load(spec: "codesize,design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Corpus/Fixture.swift", source: fixtureSource)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    let rendered = try ReportRenderer.render(report, format: .text)
    try assertMatchesGolden(actual: rendered, fileName: "analysis-corpus.golden")
}
