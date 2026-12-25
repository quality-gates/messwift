import MesswiftCore
import Testing

private struct NormalizedViolation: Equatable, Hashable {
    let rule: String
    let description: String
    let typeName: String
    let methodName: String
    let functionName: String
    let beginLine: Int

    init(_ violation: Violation) {
        self.rule = violation.rule
        self.description = violation.description
        self.typeName = violation.typeName
        self.methodName = violation.methodName
        self.functionName = violation.functionName
        self.beginLine = violation.beginLine
    }
}

private func analyzeAllRules(_ source: String) -> [NormalizedViolation] {
    let rules = RuleCatalog.allEntries.map { $0.makeConfiguredRule() }
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Fixture/ParenContract.swift", source: source)],
        rules: rules
    )
    #expect(report.errors.isEmpty, "Unexpected parse errors: \(report.errors)")
    return report.violations.map(NormalizedViolation.init)
}

@Test func metamorphicParenthesesEquivalencePreservesFindingsAcrossRulesets() {
    let baseline = """
    import Darwin

    var mutableGlobal = 0

    struct ParenContract {
        private let secret = 42
        private let other = 1
        private static let shared = 7
        static var flag = false

        private func helper() -> Int { self.secret + other }
        private static func staticHelper() -> Int { Self.shared }

        func run(_ items: [Int]) -> Int {
            print(1)
            Swift.print(2)
            exit(1)
            Darwin.exit(2)
            mutableGlobal = 1
            Self.flag = true
            var i = 0
            while i < items.count {
                i += 1
            }
            return self.helper() + Self.staticHelper()
        }
    }
    """

    let parenthesized = """
    import Darwin

    var mutableGlobal = 0

    struct ParenContract {
        private let secret = 42
        private let other = 1
        private static let shared = 7
        static var flag = false

        private func helper() -> Int { (self).secret + other }
        private static func staticHelper() -> Int { (Self).shared }

        func run(_ items: [Int]) -> Int {
            (print)(1)
            ((Swift.print))(2)
            (exit)(1)
            ((Darwin.exit))(2)
            (mutableGlobal) = 1
            (Self).flag = true
            var i = 0
            while i < (items.count) {
                i += 1
            }
            return ((self).helper)() + ((Self).staticHelper)()
        }
    }
    """

    let baseViolations = analyzeAllRules(baseline)
    let parenViolations = analyzeAllRules(parenthesized)
    #expect(parenViolations == baseViolations)
    #expect(parenViolations.contains { $0.rule == "DevelopmentCodeFragment" && $0.beginLine == 15 })
    #expect(parenViolations.contains { $0.rule == "DevelopmentCodeFragment" && $0.beginLine == 16 })
    #expect(parenViolations.contains { $0.rule == "ExitExpression" && $0.beginLine == 17 })
    #expect(parenViolations.contains { $0.rule == "CountInLoopExpression" && $0.beginLine == 22 })
    #expect(parenViolations.contains { $0.rule == "GlobalVariable" && $0.beginLine == 3 })
    #expect(parenViolations.contains { $0.rule == "GlobalVariable" && $0.beginLine == 9 })
    #expect(!parenViolations.contains { $0.rule == "UnusedPrivateField" })
    #expect(!parenViolations.contains { $0.rule == "UnusedPrivateMethod" })
    #expect(!parenViolations.contains { $0.rule == "LackOfCohesionOfMethods" })
}

@Test func parenthesizedSelfOnlyReadAndDirectRecursionPreserveFindings() throws {
    let source = """
    struct SelfOnly {
        private let secret = 42
        func read() -> Int { ((self)).secret }
        func rec(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return ((self).rec)(n - 1)
        }
    }
    """

    let violations = analyzeAllRules(source)
    #expect(violations.isEmpty)

    let cognitiveRule = try #require(
        RuleCatalog.configuredRule(named: "CognitiveComplexity", propertyOverrides: RuleProperties(["reportLevel": "2"]))
    )
    let cognitiveReport = Analyzer.analyze(
        sources: [(path: "Sources/Fixture/SelfOnly.swift", source: source)],
        rules: [cognitiveRule]
    )
    #expect(cognitiveReport.violations.count == 1)
    #expect(cognitiveReport.violations[0].methodName == "rec")
    #expect(cognitiveReport.violations[0].description.contains("cognitive complexity of 2"))
}
