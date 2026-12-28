import Foundation
import MesswiftCore
import Testing

private func analyzeSingle(
    _ source: String,
    ruleName: String,
    overrides: [String: String] = [:],
    path: String = "Sources/Fixture/Sample.swift"
) throws -> [Violation] {
    let rule = try #require(
        RuleCatalog.configuredRule(named: ruleName, propertyOverrides: RuleProperties(overrides))
    )
    let report = Analyzer.analyze(sources: [(path: path, source: source)], rules: [rule])
    #expect(report.errors.isEmpty, "Unexpected parse errors: \(report.errors)")
    return report.violations
}

private func makeIfsSource(count: Int, funcName: String = "sample") -> String {
    var lines = ["func \(funcName)(_ x: Int) -> Int {", "    var total = 0"]
    for index in 0..<count {
        lines.append("    if x == \(index) { total += 1 }")
    }
    lines.append("    return total")
    lines.append("}")
    return lines.joined(separator: "\n")
}

private func makeMethodWithPhysicalLines(_ lineCount: Int, blankLines: Int = 0) -> String {
    let bodyLines = max(0, lineCount - 2)
    var lines = ["func longFunc() {"]
    for index in 0..<bodyLines {
        if index < blankLines {
            lines.append("")
        } else {
            lines.append("    let v\(index) = \(index)")
        }
    }
    lines.append("}")
    return lines.joined(separator: "\n")
}

private func makeNestedIfs(depth: Int) -> String {
    var lines = ["func arrow(_ x: Int) -> Int {"]
    for level in 0..<depth {
        let indent = String(repeating: "    ", count: level + 1)
        lines.append("\(indent)if x > \(level) {")
    }
    let innerIndent = String(repeating: "    ", count: depth + 1)
    lines.append("\(innerIndent)return x")
    for level in stride(from: depth - 1, through: 0, by: -1) {
        let indent = String(repeating: "    ", count: level + 1)
        lines.append("\(indent)}")
    }
    lines.append("    return 0")
    lines.append("}")
    return lines.joined(separator: "\n")
}

private func makeStructWithMethods(count: Int, access: String = "", prefix: String = "work") -> String {
    var lines = ["public struct Holder {"]
    let modifier = access.isEmpty ? "" : "\(access) "
    for index in 0..<count {
        lines.append("    \(modifier)func \(prefix)\(index)() {}")
    }
    lines.append("}")
    return lines.joined(separator: "\n")
}

@Test func ruleCatalogExposesAllThirteenCodeSizeRulesByNameAndClass() {
    let rules = RuleCatalog.defaultRules(for: "codesize")
    #expect(rules.count == 13)
    #expect(RuleCatalog.defaultRules(for: "unknown").isEmpty)

    let expectedNames: Set<String> = [
        "CyclomaticComplexity",
        "NPathComplexity",
        "ExcessiveMethodLength",
        "ExcessiveClassLength",
        "ExcessiveParameterList",
        "ExcessivePublicCount",
        "TooManyFields",
        "TooManyMethods",
        "TooManyPublicMethods",
        "ExcessiveClassComplexity",
        "NestingDepth",
        "CognitiveComplexity",
        "ExcessiveReturnCount",
    ]
    #expect(Set(rules.map(\.descriptor.name)) == expectedNames)

    for rule in rules {
        #expect(rule.priority == 3)
        #expect(rule.ruleSetName == "Code Size Rules")
        #expect(RuleCatalog.entry(named: rule.descriptor.name)?.descriptor == rule.descriptor)
        #expect(RuleCatalog.entry(named: rule.descriptor.phpmdClass)?.descriptor == rule.descriptor)
    }
}

@Test func rulePropertiesAndPHPMDRegexHandleConversionsAndDelimiters() throws {
    let props = RuleProperties([
        "num": "42",
        "badNum": "abc",
        "yesVal": "YES",
        "oneVal": "1",
        "onVal": "on",
        "noVal": "no",
        "zeroVal": "0",
        "offVal": "off",
        "badBool": "maybe",
        "pattern": "/^foo/i",
    ])
    #expect(props.int("num", default: 1) == 42)
    #expect(props.int("badNum", default: 7) == 7)
    #expect(props.int("missing", default: 9) == 9)
    #expect(props.bool("yesVal", default: false))
    #expect(props.bool("oneVal", default: false))
    #expect(props.bool("onVal", default: false))
    #expect(!props.bool("noVal", default: true))
    #expect(!props.bool("zeroVal", default: true))
    #expect(!props.bool("offVal", default: true))
    #expect(props.bool("badBool", default: true))
    #expect(props.string("pattern", default: "") == "/^foo/i")

    let merged = props.merging(RuleProperties(["num": "99", "extra": "ok"]))
    #expect(merged.int("num", default: 0) == 99)
    #expect(merged.string("extra", default: "") == "ok")

    let parenRegex = try #require(PHPMDRegex.compile("(^(set|get|is|has|with))i"))
    #expect(PHPMDRegex.matches(parenRegex, in: "getValue"))
    #expect(PHPMDRegex.matches(parenRegex, in: "SETName"))
    #expect(!PHPMDRegex.matches(parenRegex, in: "compute"))

    let slashRegex = try #require(PHPMDRegex.compile("/^fetch/i"))
    #expect(PHPMDRegex.matches(slashRegex, in: "FETCHAll"))
    #expect(!PHPMDRegex.matches(slashRegex, in: "loadAll"))
    #expect(PHPMDRegex.compile("") == nil)
}

@Test func complexityMetricsComputeExactValuesAndSaturateNPathOverflow() {
    #expect(CyclomaticMetrics.complexity(of: .empty) == 1)
    #expect(NPathMetrics.complexity(of: .empty) == 1)
    #expect(NestingMetrics.depth(of: .empty) == 0)
    #expect(CognitiveMetrics.complexity(of: .empty) == 0)

    let switchNode = ControlNode.switchChoice(
        subject: ConditionFacts(logicalOps: [.and]),
        cases: [
            SwitchCaseFacts(isDefault: false, itemCount: 3, condition: ConditionFacts(logicalOps: [.or]), body: .empty),
            SwitchCaseFacts(isDefault: true, itemCount: 0, condition: .empty, body: .empty),
        ]
    )
    #expect(CyclomaticMetrics.complexity(of: switchNode) == 4)
    #expect(NPathMetrics.complexity(of: switchNode) == 6)

    let doCatchNode = ControlNode.doCatch(
        body: .branch(kind: .ifBranch, condition: .empty, thenBody: .empty, elseBody: nil),
        catches: [
            CatchFacts(line: 10, isEmpty: false, body: .empty),
            CatchFacts(line: 12, isEmpty: false, body: .branch(kind: .ifBranch, condition: .empty, thenBody: .empty, elseBody: nil)),
        ]
    )
    #expect(CyclomaticMetrics.complexity(of: doCatchNode) == 5)
    #expect(NPathMetrics.complexity(of: doCatchNode) == 5)
    #expect(NestingMetrics.depth(of: doCatchNode) == 2)
    #expect(CognitiveMetrics.complexity(of: doCatchNode) == 5)

    let closureInIf = ControlNode.branch(
        kind: .ifBranch,
        condition: .empty,
        thenBody: .closure(.branch(kind: .ifBranch, condition: .empty, thenBody: .empty, elseBody: nil)),
        elseBody: nil
    )
    #expect(NestingMetrics.depth(of: closureInIf) == 2)
    #expect(CognitiveMetrics.complexity(of: closureInIf) == 4)

    let chain = ControlNode.branch(
        kind: .ifBranch,
        condition: ConditionFacts(logicalOps: [.and, .and, .or, .and]),
        thenBody: .labeledJump,
        elseBody: .branch(
            kind: .elseIfBranch,
            condition: .empty,
            thenBody: .directRecursion,
            elseBody: .branch(kind: .ifBranch, condition: .empty, thenBody: .empty, elseBody: nil)
        )
    )
    #expect(NestingMetrics.depth(of: chain) == 2)
    #expect(CognitiveMetrics.complexity(of: chain) == 10)

    let hugeSequence = ControlNode.sequence(
        Array(repeating: .branch(kind: .ifBranch, condition: .empty, thenBody: .empty, elseBody: nil), count: 70)
    )
    #expect(NPathMetrics.complexity(of: hugeSequence) == Int.max)
}

@Test func cyclomaticComplexityBoundariesAndShowMethodsOption() throws {
    let below = try analyzeSingle(makeIfsSource(count: 8), ruleName: "CyclomaticComplexity")
    #expect(below.isEmpty)

    let at = try analyzeSingle(makeIfsSource(count: 9), ruleName: "CyclomaticComplexity")
    #expect(at.count == 1)
    #expect(at[0].description == "The function sample() has a Cyclomatic Complexity of 10. The configured cyclomatic complexity threshold is 10.")
    #expect(at[0].functionName == "sample")
    #expect(at[0].methodName.isEmpty)

    let above = try analyzeSingle(makeIfsSource(count: 10), ruleName: "CyclomaticComplexity")
    #expect(above.count == 1)
    #expect(above[0].description.contains("Cyclomatic Complexity of 11"))

    let suppressed = try analyzeSingle(
        makeIfsSource(count: 10),
        ruleName: "CyclomaticComplexity",
        overrides: ["showMethodsComplexity": "false"]
    )
    #expect(suppressed.isEmpty)
}

@Test func npathComplexityBoundariesAndOverflowSaturation() throws {
    let belowDefault = try analyzeSingle(makeIfsSource(count: 7), ruleName: "NPathComplexity")
    #expect(belowDefault.isEmpty)

    let exact200Source = """
    func exact200(_ x: Int) -> Int {
        var r = 0
        if x == 1 { r += 1 }
        if x == 2 { r += 1 }
        if x == 3 { r += 1 }
        switch x {
        case 1: r += 1
        case 2: r += 2
        case 3: r += 3
        case 4: r += 4
        default: r += 5
        }
        switch x {
        case 1: r += 1
        case 2: r += 2
        case 3: r += 3
        case 4: r += 4
        default: r += 5
        }
        return r
    }
    """
    let atDefault = try analyzeSingle(exact200Source, ruleName: "NPathComplexity")
    #expect(atDefault.count == 1)
    #expect(atDefault[0].description == "The function exact200() has an NPath complexity of 200. The configured NPath complexity threshold is 200.")

    let aboveDefault = try analyzeSingle(makeIfsSource(count: 8), ruleName: "NPathComplexity")
    #expect(aboveDefault.count == 1)
    #expect(aboveDefault[0].description.contains("NPath complexity of 256"))

    let saturated = try analyzeSingle(makeIfsSource(count: 65), ruleName: "NPathComplexity")
    #expect(saturated.count == 1)
    #expect(saturated[0].description.contains("\(Int.max)"))
}

@Test func excessiveMethodLengthBoundariesAndIgnoreWhitespace() throws {
    let below = try analyzeSingle(makeMethodWithPhysicalLines(99), ruleName: "ExcessiveMethodLength")
    #expect(below.isEmpty)

    let at = try analyzeSingle(makeMethodWithPhysicalLines(100), ruleName: "ExcessiveMethodLength")
    #expect(at.count == 1)
    #expect(at[0].description == "The function longFunc() has 100 lines of code. Current threshold is set to 100. Avoid really long methods.")

    let above = try analyzeSingle(makeMethodWithPhysicalLines(101), ruleName: "ExcessiveMethodLength")
    #expect(above.count == 1)
    #expect(above[0].description.contains("101 lines of code"))

    let padded = makeMethodWithPhysicalLines(105, blankLines: 20)
    let ignored = try analyzeSingle(
        padded,
        ruleName: "ExcessiveMethodLength",
        overrides: ["ignore-whitespace": "true"]
    )
    #expect(ignored.isEmpty)
}

@Test func excessiveClassLengthBoundariesMergedExtensionsAndIgnoreWhitespace() throws {
    func makeStruct(lines totalLines: Int, blankLines: Int = 0) -> String {
        let bodyCount = max(0, totalLines - 2)
        var lines = ["struct BigType {"]
        for index in 0..<bodyCount {
            if index < blankLines {
                lines.append("")
            } else {
                lines.append("    static let c\(index) = \(index)")
            }
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    #expect(try analyzeSingle(makeStruct(lines: 999), ruleName: "ExcessiveClassLength").isEmpty)

    let at = try analyzeSingle(makeStruct(lines: 1000), ruleName: "ExcessiveClassLength")
    #expect(at.count == 1)
    #expect(at[0].description == "The class BigType has 1000 lines of code. Current threshold is 1000. Avoid really long classes.")

    let above = try analyzeSingle(makeStruct(lines: 1001), ruleName: "ExcessiveClassLength")
    #expect(above.count == 1)

    let ignoredWhitespace = try analyzeSingle(
        makeStruct(lines: 1010, blankLines: 30),
        ruleName: "ExcessiveClassLength",
        overrides: ["ignore-whitespace": "true"]
    )
    #expect(ignoredWhitespace.isEmpty)

    let rule = try #require(RuleCatalog.configuredRule(named: "ExcessiveClassLength"))
    let partA = makeStruct(lines: 600)
    var extLines = ["extension BigType {"]
    for index in 0..<398 {
        extLines.append("    static let e\(index) = \(index)")
    }
    extLines.append("}")
    let partB = extLines.joined(separator: "\n")

    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Demo/BigType.swift", source: partA),
            (path: "Sources/Demo/BigType+Extra.swift", source: partB),
        ],
        rules: [rule]
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.count == 1)
    #expect(report.violations[0].description == "The class BigType has 1000 lines of code. Current threshold is 1000. Avoid really long classes.")
}

@Test func excessiveParameterListBoundaries() throws {
    func makeParamFunc(_ count: Int) -> String {
        let params = (0..<count).map { "p\($0): Int" }.joined(separator: ", ")
        return "func take(\(params)) {}"
    }

    #expect(try analyzeSingle(makeParamFunc(9), ruleName: "ExcessiveParameterList").isEmpty)

    let at = try analyzeSingle(makeParamFunc(10), ruleName: "ExcessiveParameterList")
    #expect(at.count == 1)
    #expect(at[0].description == "The function take has 10 parameters. Consider reducing the number of parameters to less than 10.")

    let above = try analyzeSingle(makeParamFunc(11), ruleName: "ExcessiveParameterList")
    #expect(above.count == 1)
}

@Test func excessivePublicCountBoundariesAndSkipsProtocols() throws {
    func makePublicStruct(fields: Int, methods: Int) -> String {
        var lines = ["public struct Surface {"]
        for index in 0..<fields {
            lines.append("    public let f\(index): Int = \(index)")
        }
        for index in 0..<methods {
            lines.append("    public func m\(index)() {}")
        }
        lines.append("    private func hidden() {}")
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    #expect(try analyzeSingle(makePublicStruct(fields: 20, methods: 24), ruleName: "ExcessivePublicCount").isEmpty)

    let at = try analyzeSingle(makePublicStruct(fields: 20, methods: 25), ruleName: "ExcessivePublicCount")
    #expect(at.count == 1)
    #expect(at[0].description == "The struct Surface has 45 public methods and attributes. Consider reducing the number of public items to less than 45.")

    let above = try analyzeSingle(makePublicStruct(fields: 21, methods: 25), ruleName: "ExcessivePublicCount")
    #expect(above.count == 1)

    var protoLines = ["public protocol HugeProto {"]
    for index in 0..<50 {
        protoLines.append("    func req\(index)()")
    }
    protoLines.append("}")
    let protoViolations = try analyzeSingle(
        protoLines.joined(separator: "\n"),
        ruleName: "ExcessivePublicCount",
        overrides: ["minimum": "1"]
    )
    #expect(protoViolations.isEmpty)
}

@Test func tooManyFieldsBoundariesAndComputedPropertiesExcluded() throws {
    func makeFieldStruct(stored: Int, computed: Int = 0) -> String {
        var lines = ["struct Record {"]
        for index in 0..<stored {
            lines.append("    let f\(index): Int")
        }
        for index in 0..<computed {
            lines.append("    var c\(index): Int { \(index) }")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    #expect(try analyzeSingle(makeFieldStruct(stored: 14), ruleName: "TooManyFields").isEmpty)
    #expect(try analyzeSingle(makeFieldStruct(stored: 15, computed: 5), ruleName: "TooManyFields").isEmpty)

    let above = try analyzeSingle(makeFieldStruct(stored: 16), ruleName: "TooManyFields")
    #expect(above.count == 1)
    #expect(above[0].description == "The struct Record has 16 fields. Consider redesigning Record to keep the number of fields under 15.")
}

@Test func tooManyMethodsBoundariesProtocolsAndIgnorePattern() throws {
    #expect(try analyzeSingle(makeStructWithMethods(count: 24), ruleName: "TooManyMethods").isEmpty)
    #expect(try analyzeSingle(makeStructWithMethods(count: 25), ruleName: "TooManyMethods").isEmpty)

    let aboveNominal = try analyzeSingle(makeStructWithMethods(count: 26), ruleName: "TooManyMethods")
    #expect(aboveNominal.count == 1)
    #expect(aboveNominal[0].description == "The struct Holder has 26 non-getter- and setter-methods. Consider refactoring Holder to keep number of methods under 25.")

    func makeProtocol(methods: Int) -> String {
        var lines = ["protocol Service {"]
        for index in 0..<methods {
            lines.append("    func handle\(index)()")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    #expect(try analyzeSingle(makeProtocol(methods: 9), ruleName: "TooManyMethods").isEmpty)
    #expect(try analyzeSingle(makeProtocol(methods: 10), ruleName: "TooManyMethods").isEmpty)

    let aboveProto = try analyzeSingle(makeProtocol(methods: 11), ruleName: "TooManyMethods")
    #expect(aboveProto.count == 1)
    #expect(aboveProto[0].description == "The protocol Service has 11 non-getter- and setter-methods. Consider refactoring Service to keep number of methods under 10.")

    let ignoredGetters = makeStructWithMethods(count: 30, prefix: "getField")
    #expect(try analyzeSingle(ignoredGetters, ruleName: "TooManyMethods").isEmpty)

    let customIgnored = try analyzeSingle(
        makeStructWithMethods(count: 26, prefix: "work"),
        ruleName: "TooManyMethods",
        overrides: ["ignorepattern": "/^work/i"]
    )
    #expect(customIgnored.isEmpty)
}

@Test func tooManyPublicMethodsBoundariesIgnorePatternAndSkipsProtocols() throws {
    #expect(try analyzeSingle(makeStructWithMethods(count: 9, access: "public"), ruleName: "TooManyPublicMethods").isEmpty)
    #expect(try analyzeSingle(makeStructWithMethods(count: 10, access: "public"), ruleName: "TooManyPublicMethods").isEmpty)

    let above = try analyzeSingle(makeStructWithMethods(count: 11, access: "public"), ruleName: "TooManyPublicMethods")
    #expect(above.count == 1)
    #expect(above[0].description == "The struct Holder has 11 public methods. Consider refactoring Holder to keep number of public methods under 10.")

    let internalOnly = makeStructWithMethods(count: 15, access: "internal")
    #expect(try analyzeSingle(internalOnly, ruleName: "TooManyPublicMethods").isEmpty)

    let ignoredPublic = makeStructWithMethods(count: 15, access: "public", prefix: "withOption")
    #expect(try analyzeSingle(ignoredPublic, ruleName: "TooManyPublicMethods").isEmpty)

    var protoLines = ["public protocol WideContract {"]
    for index in 0..<15 {
        protoLines.append("    func op\(index)()")
    }
    protoLines.append("}")
    #expect(try analyzeSingle(protoLines.joined(separator: "\n"), ruleName: "TooManyPublicMethods").isEmpty)
}

@Test func excessiveClassComplexityBoundariesAndSkipsProtocols() throws {
    func makeWMCClass(totalCCN: Int) -> String {
        var lines = ["class Engine {"]
        let methodCount = totalCCN / 5
        let remainder = totalCCN % 5
        for index in 0..<methodCount {
            lines.append("    func m\(index)(_ x: Int) -> Int {")
            lines.append("        var s = 0")
            for branch in 0..<4 {
                lines.append("        if x == \(branch) { s += 1 }")
            }
            lines.append("        return s")
            lines.append("    }")
        }
        if remainder > 0 {
            lines.append("    func rem(_ x: Int) -> Int {")
            lines.append("        var s = 0")
            for branch in 0..<(remainder - 1) {
                lines.append("        if x == \(branch) { s += 1 }")
            }
            lines.append("        return s")
            lines.append("    }")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    #expect(try analyzeSingle(makeWMCClass(totalCCN: 49), ruleName: "ExcessiveClassComplexity").isEmpty)

    let at = try analyzeSingle(makeWMCClass(totalCCN: 50), ruleName: "ExcessiveClassComplexity")
    #expect(at.count == 1)
    #expect(at[0].description == "The class Engine has an overall complexity of 50 which is very high. The configured complexity threshold is 50.")

    let above = try analyzeSingle(makeWMCClass(totalCCN: 51), ruleName: "ExcessiveClassComplexity")
    #expect(above.count == 1)

    let protoSource = """
    protocol P {
        func a()
        func b()
    }
    """
    #expect(try analyzeSingle(protoSource, ruleName: "ExcessiveClassComplexity", overrides: ["maximum": "1"]).isEmpty)
}

@Test func nestingDepthBoundariesAndElseIfChain() throws {
    #expect(try analyzeSingle(makeNestedIfs(depth: 4), ruleName: "NestingDepth").isEmpty)
    #expect(try analyzeSingle(makeNestedIfs(depth: 5), ruleName: "NestingDepth").isEmpty)

    let above = try analyzeSingle(makeNestedIfs(depth: 6), ruleName: "NestingDepth")
    #expect(above.count == 1)
    #expect(above[0].description == "The function arrow() has a nesting depth of 6. The configured nesting depth threshold is 5. Avoid deeply nested control flow.")

    let flatElseIfChain = """
    func ladder(_ x: Int) -> Int {
        if x == 1 { return 1 }
        else if x == 2 { return 2 }
        else if x == 3 { return 3 }
        else if x == 4 { return 4 }
        else if x == 5 { return 5 }
        else if x == 6 { return 6 }
        else if x == 7 { return 7 }
        else { return 0 }
    }
    """
    #expect(try analyzeSingle(flatElseIfChain, ruleName: "NestingDepth", overrides: ["maxdepth": "1"]).isEmpty)
}

@Test func cognitiveComplexityBoundaries() throws {
    let below = try analyzeSingle(makeIfsSource(count: 19), ruleName: "CognitiveComplexity")
    #expect(below.isEmpty)

    let at = try analyzeSingle(makeIfsSource(count: 20), ruleName: "CognitiveComplexity")
    #expect(at.count == 1)
    #expect(at[0].description == "The function sample() has a cognitive complexity of 20. The configured cognitive complexity threshold is 20.")

    let above = try analyzeSingle(makeIfsSource(count: 21), ruleName: "CognitiveComplexity")
    #expect(above.count == 1)
}

@Test func excessiveReturnCountBoundaries() throws {
    let two = "func pair() -> (Int, Int) { (1, 2) }"
    let three = "func triple() -> (Int, Int, Int) { (1, 2, 3) }"
    let four = "func quad() -> (Int, Int, Int, Int) { (1, 2, 3, 4) }"

    #expect(try analyzeSingle(two, ruleName: "ExcessiveReturnCount").isEmpty)
    #expect(try analyzeSingle(three, ruleName: "ExcessiveReturnCount").isEmpty)

    let above = try analyzeSingle(four, ruleName: "ExcessiveReturnCount")
    #expect(above.count == 1)
    #expect(above[0].description == "The function quad() has 4 return values. Consider reducing the number of results to less than 3, or returning a struct.")
}

@Test func analyzerCollectsErrorsWithoutAbortingAndSortsViolationsDeterministically() throws {
    let rule = try #require(RuleCatalog.configuredRule(named: "ExcessiveReturnCount"))
    let fileB = """
    func second() -> (Int, Int, Int, Int) { (1, 2, 3, 4) }
    func first() -> (Int, Int, Int, Int) { (1, 2, 3, 4) }
    """
    let fileA = """
    func alpha() -> (Int, Int, Int, Int) { (1, 2, 3, 4) }
    """
    let broken = "func broken( {"

    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Demo/ZFile.swift", source: fileB),
            (path: "Sources/Demo/Broken.swift", source: broken),
            (path: "Sources/Demo/AFile.swift", source: fileA),
        ],
        rules: [rule]
    )

    #expect(report.errors.count == 1)
    #expect(report.errors[0].file == "Sources/Demo/Broken.swift")
    #expect(report.violations.count == 3)
    #expect(report.violations.map(\.file) == [
        "Sources/Demo/AFile.swift",
        "Sources/Demo/ZFile.swift",
        "Sources/Demo/ZFile.swift",
    ])
    #expect(report.violations.map(\.functionName) == ["alpha", "second", "first"])
}

@Test func violationMetadataCapturesMethodOwnerAndAnalyzeFilesCollectsMissingPaths() throws {
    let source = """
    struct Worker {
        func compute(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> (Int, Int, Int, Int) {
            (a, b, c, d)
        }
    }
    """
    let violations = try analyzeSingle(
        source,
        ruleName: "ExcessiveReturnCount",
        path: "Sources/MyPkg/Worker.swift"
    )
    #expect(violations.count == 1)
    let violation = violations[0]
    #expect(violation.rule == "ExcessiveReturnCount")
    #expect(violation.ruleSet == "Code Size Rules")
    #expect(violation.priority == 3)
    #expect(violation.packageName == "MyPkg")
    #expect(violation.typeName == "Worker")
    #expect(violation.methodName == "compute")
    #expect(violation.functionName.isEmpty)
    #expect(violation.beginLine == 2)
    #expect(violation.endLine == 4)
    #expect(violation.description == "The method compute() has 4 return values. Consider reducing the number of results to less than 3, or returning a struct.")

    let rule = try #require(RuleCatalog.configuredRule(named: "ExcessiveReturnCount"))
    let missingReport = Analyzer.analyzeFiles(
        paths: ["/nonexistent/messwift-missing-file.swift"],
        rules: [rule]
    )
    #expect(missingReport.errors.count == 1)
    #expect(missingReport.violations.isEmpty)
}

@Test func guardConditionChainingAndPropertyInitializerCallsAreTrackedAsUsed() throws {
    let source = """
    enum Registry {
        static let items = [buildItem()]

        private static func buildItem() -> Int {
            parse("42")
        }

        private static func parse(_ text: String?) -> Int {
            guard let raw = text, let value = Int(raw) else {
                return 0
            }
            return value
        }
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Sources/App/Registry.swift").get()
    let registry = try #require(facts.typeFragments.first)
    #expect(registry.calledMemberNames.contains("buildItem"))

    let parseMethod = try #require(registry.methods.first { $0.name == "parse" })
    #expect(parseMethod.usage.locals.filter { !$0.isRead }.isEmpty)
}

@Test func privateExtensionMergesIntoNominalTypeForTooManyMethodsAndSetsFileprivateAccess() throws {
    var lines = ["struct Foo {"]
    for index in 0..<13 {
        lines.append("    func base\(index)() {}")
    }
    lines.append("}")
    lines.append("private extension Foo {")
    for index in 0..<13 {
        lines.append("    func helper\(index)() {}")
    }
    lines.append("}")
    let source = lines.joined(separator: "\n")

    let tooMany = try analyzeSingle(source, ruleName: "TooManyMethods")
    #expect(tooMany.count == 1)
    #expect(tooMany[0].description == "The struct Foo has 26 non-getter- and setter-methods. Consider refactoring Foo to keep number of methods under 25.")

    let facts = try SourceParser.parse(source: source, path: "Sources/Demo/Foo.swift").get()
    let project = TypeMerger.merge(files: [facts])
    #expect(project.types.count == 1)
    let foo = try #require(project.types.first)
    let extMethods = foo.methods.filter { $0.name.hasPrefix("helper") }
    #expect(extMethods.count == 13)
    #expect(extMethods.allSatisfy { $0.signature.access == .fileprivate })
}

@Test func cognitiveComplexityCountsElseWithSimpleReturnAndKeepsTernaryAtOne() throws {
    func makeIfElseReturns(count: Int) -> String {
        var lines = ["func branchy(_ a: Bool) -> Int {"]
        for _ in 0..<count {
            lines.append("    if a { return 1 } else { return 0 }")
        }
        lines.append("    return 0")
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    let nineIfElse = try analyzeSingle(makeIfElseReturns(count: 9), ruleName: "CognitiveComplexity")
    #expect(nineIfElse.isEmpty)

    let tenIfElse = try analyzeSingle(makeIfElseReturns(count: 10), ruleName: "CognitiveComplexity")
    #expect(tenIfElse.count == 1)
    #expect(tenIfElse[0].description == "The function branchy() has a cognitive complexity of 20. The configured cognitive complexity threshold is 20.")

    var ternaryLines = ["func ternaries(_ a: Bool) -> Int {", "    var total = 0"]
    for _ in 0..<10 {
        ternaryLines.append("    total += a ? 1 : 0")
    }
    ternaryLines.append("    return total")
    ternaryLines.append("}")
    #expect(try analyzeSingle(ternaryLines.joined(separator: "\n"), ruleName: "CognitiveComplexity").isEmpty)
}

@Test func conditionalCompilationMembersAndSwitchCasesContributeToMetrics() throws {
    var typeLines = ["struct ConditionalType {"]
    for index in 0..<15 {
        typeLines.append("    func a\(index)() {}")
    }
    typeLines.append("    #if DEBUG")
    for index in 0..<11 {
        typeLines.append("    func d\(index)() {}")
    }
    typeLines.append("    #endif")
    typeLines.append("}")
    let typeViolations = try analyzeSingle(typeLines.joined(separator: "\n"), ruleName: "TooManyMethods")
    #expect(typeViolations.count == 1)
    #expect(typeViolations[0].description.contains("has 26 non-getter- and setter-methods"))

    let switchSource = """
    func route(_ code: Int) -> Int {
        switch code {
        case 1: return 1
        case 2: return 2
        case 3: return 3
        case 4: return 4
        #if DEBUG
        case 5: return 5
        case 6: return 6
        case 7: return 7
        case 8: return 8
        case 9: return 9
        #endif
        default: return 0
        }
    }
    """
    let ccnViolations = try analyzeSingle(switchSource, ruleName: "CyclomaticComplexity")
    #expect(ccnViolations.count == 1)
    #expect(ccnViolations[0].description.contains("Cyclomatic Complexity of 10"))
}

@Test func propertyAndSubscriptAccessorsEvaluateNPathIndependently() throws {
    let cleanSource = """
    struct Holder {
        var backing: Int = 0

        var value: Int {
            get {
                var result = backing
                if result > 1 { result += 1 }
                if result > 2 { result += 2 }
                if result > 3 { result += 3 }
                if result > 4 { result += 4 }
                return result
            }
            set {
                var next = newValue
                if next > 1 { next += 1 }
                if next > 2 { next += 2 }
                if next > 3 { next += 3 }
                if next > 4 { next += 4 }
                backing = next
            }
        }

        subscript(index: Int) -> Int {
            get {
                var result = backing + index
                if result > 1 { result += 1 }
                if result > 2 { result += 2 }
                if result > 3 { result += 3 }
                if result > 4 { result += 4 }
                return result
            }
            set {
                var next = newValue + index
                if next > 1 { next += 1 }
                if next > 2 { next += 2 }
                if next > 3 { next += 3 }
                if next > 4 { next += 4 }
                backing = next
            }
        }
    }
    """
    #expect(try analyzeSingle(cleanSource, ruleName: "NPathComplexity").isEmpty)

    let complexGetter = """
    struct ComplexHolder {
        var backing: Int = 0

        var value: Int {
            get {
                var result = backing
                if result > 1 { result += 1 }
                if result > 2 { result += 2 }
                if result > 3 { result += 3 }
                if result > 4 { result += 4 }
                if result > 5 { result += 5 }
                if result > 6 { result += 6 }
                if result > 7 { result += 7 }
                if result > 8 { result += 8 }
                return result
            }
            set {
                backing = newValue
            }
        }
    }
    """
    let violations = try analyzeSingle(complexGetter, ruleName: "NPathComplexity")
    #expect(violations.count == 1)
    #expect(violations[0].description.contains("NPath complexity of 256"))
}

@Test func subscriptAccessorOrderDoesNotChangeExcessiveClassComplexity() throws {
    let getFirst = """
    struct Table {
        private var data: [Int] = []

        subscript(index: Int) -> Int {
            get {
                if index < 0 { return 0 }
                if index >= data.count { return -1 }
                return data[index]
            }
            set {
                if index >= 0 && index < data.count {
                    data[index] = newValue
                }
            }
        }
    }
    """

    let setFirst = """
    struct Table {
        private var data: [Int] = []

        subscript(index: Int) -> Int {
            set {
                if index >= 0 && index < data.count {
                    data[index] = newValue
                }
            }
            get {
                if index < 0 { return 0 }
                if index >= data.count { return -1 }
                return data[index]
            }
        }
    }
    """

    let getFirstViolations = try analyzeSingle(
        getFirst,
        ruleName: "ExcessiveClassComplexity",
        overrides: ["maximum": "6"]
    )
    let setFirstViolations = try analyzeSingle(
        setFirst,
        ruleName: "ExcessiveClassComplexity",
        overrides: ["maximum": "6"]
    )
    #expect(getFirstViolations.count == 1)
    #expect(setFirstViolations.count == 1)
    #expect(getFirstViolations[0].description == setFirstViolations[0].description)
    #expect(getFirstViolations[0].description.contains("overall complexity of 6"))

    #expect(try analyzeSingle(
        getFirst,
        ruleName: "ExcessiveClassComplexity",
        overrides: ["maximum": "7"]
    ).isEmpty)
    #expect(try analyzeSingle(
        setFirst,
        ruleName: "ExcessiveClassComplexity",
        overrides: ["maximum": "7"]
    ).isEmpty)
}

@Test func subscriptsCountOnceTowardMethodAndPublicCountsAndComputedPropertiesDoNotInflateWMC() throws {
    let source = """
    public struct Matrix {
        private var cells: [Int] = []

        public func alpha() {}
        public func beta() {}

        public subscript(index: Int) -> Int {
            get {
                if index < 0 { return 0 }
                if index >= cells.count { return -1 }
                return cells[index]
            }
            set {
                if index >= 0 && index < cells.count {
                    cells[index] = newValue
                }
            }
        }

        private var summary: Int {
            get {
                var total = 0
                if cells.isEmpty { total += 1 }
                if cells.count > 1 { total += 2 }
                if cells.count > 2 { total += 3 }
                if cells.count > 3 { total += 4 }
                return total
            }
            set {
                if newValue > 0 { cells.append(newValue) }
            }
        }
    }
    """

    let tooManyAtTwo = try analyzeSingle(
        source,
        ruleName: "TooManyMethods",
        overrides: ["maxmethods": "2"]
    )
    #expect(tooManyAtTwo.count == 1)
    #expect(tooManyAtTwo[0].description.contains("has 3 non-getter- and setter-methods"))
    #expect(try analyzeSingle(
        source,
        ruleName: "TooManyMethods",
        overrides: ["maxmethods": "3"]
    ).isEmpty)

    let tooManyPublicAtTwo = try analyzeSingle(
        source,
        ruleName: "TooManyPublicMethods",
        overrides: ["maxmethods": "2"]
    )
    #expect(tooManyPublicAtTwo.count == 1)
    #expect(tooManyPublicAtTwo[0].description.contains("has 3 public methods"))
    #expect(try analyzeSingle(
        source,
        ruleName: "TooManyPublicMethods",
        overrides: ["maxmethods": "3"]
    ).isEmpty)

    let publicCountAtThree = try analyzeSingle(
        source,
        ruleName: "ExcessivePublicCount",
        overrides: ["minimum": "3"]
    )
    #expect(publicCountAtThree.count == 1)
    #expect(publicCountAtThree[0].description.contains("has 3 public methods and attributes"))
    #expect(try analyzeSingle(
        source,
        ruleName: "ExcessivePublicCount",
        overrides: ["minimum": "4"]
    ).isEmpty)

    let wmcAtEight = try analyzeSingle(
        source,
        ruleName: "ExcessiveClassComplexity",
        overrides: ["maximum": "8"]
    )
    #expect(wmcAtEight.count == 1)
    #expect(wmcAtEight[0].description.contains("overall complexity of 8"))
    #expect(try analyzeSingle(
        source,
        ruleName: "ExcessiveClassComplexity",
        overrides: ["maximum": "9"]
    ).isEmpty)
}


@Test func excessiveReturnCountLooksThroughOptionalAndParenthesizedTypes() throws {
    let source = """
    func below() -> (Int, Int)? { nil }
    func at() -> Optional<(Int, Int, Int)> { nil }
    func above() -> (Int, Int, Int, Int)? { nil }
    func implicit() -> (Int, Int, Int, Int)! { nil }
    func grouped() -> ((Int, Int, Int, Int)) { (1, 2, 3, 4) }
    func generic() -> Optional<(Int, Int, Int, Int)> { nil }
    func nested() async throws -> Swift.Optional<(a: Int, b: Int, c: Int, d: Int)>? { nil }
    func array() -> [(Int, Int, Int, Int)] { [] }
    func pair() -> ((Int, Int, Int, Int), Int)? { nil }
    enum Other { struct Optional<T> {} }
    func custom() -> Other.Optional<(Int, Int, Int, Int)> { .init() }
    """
    let hits = try analyzeSingle(source, ruleName: "ExcessiveReturnCount")
    #expect(hits.map(\.beginLine) == [3, 4, 5, 6, 7])
    #expect(hits.allSatisfy { $0.description.contains("4 return values") })
    let custom = """
    enum Swift<T> { struct Optional<U> {} }
    func f() -> Swift<Int>.Optional<(Int, Int, Int, Int)> { .init() }
    """
    #expect(try analyzeSingle(custom, ruleName: "ExcessiveReturnCount").isEmpty)
}

@Test func excessiveReturnCountPreservesOptionalVoidAsOneResult() throws {
    let source = """
    func empty() -> () {}
    func optional() -> ()? { nil }
    func named() -> Void? { nil }
    """
    let hits = try analyzeSingle(source, ruleName: "ExcessiveReturnCount", overrides: ["maxresults": "0"])
    #expect(hits.map(\.beginLine) == [2, 3])
}
