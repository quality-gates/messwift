import MesswiftCore
import Testing

private func analyzeNested(_ source: String, ruleset: String = "codesize,design,unusedcode") throws -> [Violation] {
    let loaded = try RulesetLoader.load(spec: ruleset)
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Fixture/Nested.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty, "Unexpected parse errors: \(report.errors)")
    return report.violations
}

@Test func nestedFunctionsTriggerAllFunctionRulesWithoutDoubleReportingOrBreakingOuterCaptures() throws {
    let source = """
    func outer(_ outerUsed: Int, _ outerDead: Int) -> Int {
        let capturedLocal = outerUsed + 1
        let deadOuterLocal = 0
        func inner(
            _ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int,
            _ f: Int, _ g: Int, _ h: Int, _ i: Int, _ j: Int, _ k: Int
        ) -> Int {
            let deadInnerLocal = 99
            print(a)
            do {
                if a == 1 { return capturedLocal }
                if a == 2 { return 2 }
                if a == 3 { return 3 }
                if a == 4 { return 4 }
                if a == 5 { return 5 }
                if a == 6 { return 6 }
                if a == 7 { return 7 }
                if a == 8 { return 8 }
                if a == 9 { return 9 }
                if a == 10 { return 10 }
            } catch {}
            return a
        }
        return inner(outerUsed, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }
    """

    let violations = try analyzeNested(source)

    #expect(violations.contains { $0.rule == "ExcessiveParameterList" && $0.functionName == "inner" })
    #expect(violations.contains { $0.rule == "CyclomaticComplexity" && $0.functionName == "inner" })
    #expect(violations.contains { $0.rule == "EmptyCatchBlock" && $0.functionName == "inner" })

    let debugHits = violations.filter { $0.rule == "DevelopmentCodeFragment" }
    #expect(debugHits.count == 1)
    #expect(debugHits.first?.functionName == "inner")

    let deadInnerHits = violations.filter {
        $0.rule == "UnusedLocalVariable" && $0.description.contains("'deadInnerLocal'")
    }
    #expect(deadInnerHits.count == 1)
    #expect(deadInnerHits.first?.functionName == "inner")

    let outerLocalHits = violations.filter {
        $0.rule == "UnusedLocalVariable" && $0.functionName == "outer"
    }
    #expect(outerLocalHits.map(\.description) == [
        "Avoid unused local variables such as 'deadOuterLocal'.",
    ])

    let outerParamHits = violations.filter {
        $0.rule == "UnusedFormalParameter" && $0.functionName == "outer"
    }
    #expect(outerParamHits.map(\.description) == [
        "Avoid unused parameters such as 'outerDead'.",
    ])

    let innerParamHits = violations.filter {
        $0.rule == "UnusedFormalParameter" && $0.functionName == "inner"
    }
    #expect(innerParamHits.count == 10)
}

@Test func localTypesInsideFunctionBodiesAreAnalyzedAndDoNotCollideAcrossSiblingFunctions() throws {
    let source = """
    func first() {
        struct LocalBox {
            private let deadField = 1
            private func deadMethod() {}
            let f1 = 1; let f2 = 2; let f3 = 3; let f4 = 4
            let f5 = 5; let f6 = 6; let f7 = 7; let f8 = 8
            func emit() { print(1) }
        }
        LocalBox().emit()
    }

    func second() {
        struct LocalBox {
            let g1 = 1; let g2 = 2; let g3 = 3; let g4 = 4
            let g5 = 5; let g6 = 6; let g7 = 7; let g8 = 8
            let g9 = 9
        }
        _ = LocalBox()
    }

    struct Host {
        private let secret = 7
        func run() -> Int {
            func deep() -> Int {
                func leaf(_ unusedLeaf: Int) -> Int {
                    return secret
                }
                return leaf(1)
            }
            return deep()
        }
    }
    """

    let violations = try analyzeNested(source)
    #expect(violations.contains { $0.rule == "UnusedPrivateField" && $0.typeName == "LocalBox" && $0.description.contains("'deadField'") })
    #expect(violations.contains { $0.rule == "UnusedPrivateMethod" && $0.typeName == "LocalBox" && $0.description.contains("'deadMethod'") })
    #expect(violations.contains { $0.rule == "DevelopmentCodeFragment" && $0.typeName == "LocalBox" && $0.methodName == "emit" })
    #expect(!violations.contains { $0.rule == "TooManyFields" })
    #expect(!violations.contains { $0.rule == "UnusedPrivateField" && $0.typeName == "Host" })
    #expect(violations.contains { $0.rule == "UnusedFormalParameter" && $0.functionName == "leaf" && $0.description.contains("'unusedLeaf'") })
}

@Test func nestedFunctionAndLocalTypeThresholdsFollowBelowAtAboveBoundaries() throws {
    let source = """
    func thresholdHost(_ x: Int) -> Int {
        func belowNine(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int, _ i: Int) -> Int {
            if a == 1 { return b }
            if a == 2 { return c }
            if a == 3 { return d }
            if a == 4 { return e }
            if a == 5 { return f }
            if a == 6 { return g }
            if a == 7 { return h }
            if a == 8 { return i }
            return a
        }

        func atTen(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int, _ i: Int, _ j: Int) -> Int {
            if a == 1 { return b }
            if a == 2 { return c }
            if a == 3 { return d }
            if a == 4 { return e }
            if a == 5 { return f }
            if a == 6 { return g }
            if a == 7 { return h }
            if a == 8 { return i }
            if a == 9 { return j }
            return a
        }

        struct AtFifteen {
            let f01 = 1; let f02 = 2; let f03 = 3; let f04 = 4; let f05 = 5
            let f06 = 6; let f07 = 7; let f08 = 8; let f09 = 9; let f10 = 10
            let f11 = 11; let f12 = 12; let f13 = 13; let f14 = 14; let f15 = 15
        }

        struct AboveSixteen {
            let f01 = 1; let f02 = 2; let f03 = 3; let f04 = 4; let f05 = 5
            let f06 = 6; let f07 = 7; let f08 = 8; let f09 = 9; let f10 = 10
            let f11 = 11; let f12 = 12; let f13 = 13; let f14 = 14; let f15 = 15
            let f16 = 16
        }

        _ = (AtFifteen(), AboveSixteen())
        return belowNine(x, 0, 0, 0, 0, 0, 0, 0, 0) + atTen(x, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }
    """

    let violations = try analyzeNested(source, ruleset: "codesize")
    #expect(violations.filter { $0.rule == "ExcessiveParameterList" }.map(\.functionName) == ["atTen"])
    #expect(violations.filter { $0.rule == "CyclomaticComplexity" }.map(\.functionName) == ["atTen"])
    #expect(violations.filter { $0.rule == "TooManyFields" }.map(\.typeName) == ["AboveSixteen"])
}
