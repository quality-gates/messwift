import Testing
@testable import MesswiftCore

struct ReboundSelfCase: Sendable, CustomTestStringConvertible {
    let name: String
    let body: String
    var testDescription: String { name }
}

private func unusedPrivateMembers(whenBodyIs body: String) throws -> [String] {
    let source = """
    struct Bound<T> {
        let value: T
        var maybe: T? { value }
        func each(_ f: (T, Int) -> Int) -> Int { f(value, 1) }
    }
    struct Other { let store = 7; func ping() -> Int { 1 } }
    final class Owner {
        private let store = 1
        private func ping() -> Int { 2 }
        func go(b: Bound<Owner>, pair: Bound<(Owner, Int)>, all: [Owner]) -> Int {
            \(body)
        }
    }
    """
    let report = Analyzer.analyze(
        sources: [(path: "Sources/App/Rebound.swift", source: source)],
        rules: try RulesetLoader.load(spec: "unusedcode").rules
    )
    #expect(report.errors.isEmpty)
    return report.violations.map(\.rule).filter { $0.hasPrefix("UnusedPrivate") }.sorted()
}

private let use = "self.store + self.ping()"

private let untypedRebinding: [ReboundSelfCase] = [
    ReboundSelfCase(name: "let", body: "let `self` = b.value; return \(use)"),
    ReboundSelfCase(name: "tuple", body: "let (`self`, n) = pair.value; return n + \(use)"),
    ReboundSelfCase(name: "guard let", body: "guard let `self` = b.maybe else { return 0 }; return \(use)"),
    ReboundSelfCase(name: "if let", body: "if let `self` = b.maybe { return \(use) }; return 0"),
    ReboundSelfCase(name: "if case", body: "if case .some(let `self`) = b.maybe { return \(use) }; return 0"),
    ReboundSelfCase(name: "switch case", body: "switch pair.value { case (let `self`, let n): return n + \(use) }"),
    ReboundSelfCase(name: "for", body: "for `self` in all { return \(use) }; return 0"),
    ReboundSelfCase(name: "closure parameter", body: "return b.each { `self`, n in n + \(use) }"),
    ReboundSelfCase(name: "closure capture", body: "let f = { [`self` = b.value] in \(use) }; return f()"),
    ReboundSelfCase(name: "nested function", body: """
    func inner() -> Int { let `self` = b.value; return \(use) }
    return inner()
    """),
    ReboundSelfCase(name: "declared as the owner", body: "let `self`: Owner = b.value; return \(use)"),
]

private let foreignRebinding: [ReboundSelfCase] = [
    ReboundSelfCase(name: "let", body: "let `self`: Other = Other(); return \(use)"),
    ReboundSelfCase(name: "for", body: "for `self`: Other in [Other()] { return \(use) }; return 0"),
    ReboundSelfCase(name: "closure parameter", body: "let f = { (`self`: Other) in \(use) }; return f(Other())"),
    ReboundSelfCase(name: "nested function parameter", body: """
    func inner(_ `self`: Other) -> Int { \(use) }
    return inner(Other())
    """),
]

@Test("a self rebound without a declared type is the owner", arguments: untypedRebinding)
func untypedReboundSelfKeepsPrivateMembers(_ testCase: ReboundSelfCase) throws {
    #expect(try unusedPrivateMembers(whenBodyIs: testCase.body).isEmpty)
}

@Test("a self declared as another type is not the owner", arguments: foreignRebinding)
func foreignReboundSelfReportsPrivateMembers(_ testCase: ReboundSelfCase) throws {
    #expect(try unusedPrivateMembers(whenBodyIs: testCase.body) == ["UnusedPrivateField", "UnusedPrivateMethod"])
}
