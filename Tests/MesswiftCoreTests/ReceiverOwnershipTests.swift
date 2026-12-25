import MesswiftCore
import Testing

struct OwnershipCase: Sendable, CustomTestStringConvertible {
    let name: String
    let source: String
    var expected: [String] = []

    var testDescription: String { name }
}

private func unusedPrivateMethods(in source: String) throws -> [String] {
    let loaded = try RulesetLoader.load(spec: "unusedcode/UnusedPrivateMethod")
    let report = Analyzer.analyze(sources: [(path: "Sources/Own/Case.swift", source: source)], rules: loaded.rules)
    #expect(report.errors.isEmpty)
    return report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" }
}

private let usedThroughOpenReceiver: [OwnershipCase] = [
    OwnershipCase(name: "extension of a type alias", source: """
    struct Foo { var a = 1 }
    typealias Handler = Foo
    fileprivate extension Handler { func x() -> Int { a } }
    struct U { func go(_ f: Foo) -> Int { f.x() } }
    """),
    OwnershipCase(name: "external type with an external conformance", source: """
    import Foundation
    extension Data { func a() -> Int { 1 } }
    struct User { func a(_ d: Data) -> Int { d.twice() } }
    fileprivate extension Sequence { func twice() -> Int { 2 } }
    """),
    OwnershipCase(name: "curried call on an external type", source: """
    import Foundation
    extension Data { func a() -> Int { 1 } }
    fileprivate extension Sequence { func x() -> Int { 1 } }
    struct U { func go(_ d: Data) -> Int { Data.x(d)() } }
    """),
    OwnershipCase(name: "scanned type with an external refining protocol", source: """
    struct Mine: RandomAccessCollection {
      var startIndex: Int { 0 }
      var endIndex: Int { 1 }
      subscript(i: Int) -> Int { i }
    }
    struct User {
      func a(_ d: Mine) -> Int { d.twice() }
      func b(_ s: Substring.UTF8View) -> Int { s.thrice() }
    }
    fileprivate extension Sequence { func twice() -> Int { 2 } }
    fileprivate extension Sequence { func thrice() -> Int { 3 } }
    """),
    OwnershipCase(name: "optional receiver", source: """
    extension Int { func foo() -> Int { self } }
    fileprivate extension Optional { func x() -> Int { 1 } }
    struct U { func go(_ f: Int?) -> Int { f.x() } }
    """),
    OwnershipCase(name: "external superclass", source: """
    import Foundation
    extension OperationQueue { func a() {} }
    fileprivate extension NSObject { func x() -> Int { 1 } }
    struct U { func go(_ q: OperationQueue) -> Int { q.x() } }
    """),
    OwnershipCase(name: "class whose superclass is in a file outside the scan", source: """
    class Base { fileprivate func x() -> Int { 1 } }
    class Kid: Middle { func y() -> Int { 1 } }
    struct U { func go(_ k: Kid) -> Int { k.x() } }
    """),
    OwnershipCase(name: "local subclass of a local class", source: """
    func outer() -> Int {
      class A { fileprivate func x() -> Int { 1 } }
      class B: A {}
      let b = B()
      return b.x()
    }
    """),
    OwnershipCase(name: "local subclass that shadows a file type", source: """
    struct B {}
    class A { fileprivate func x() -> Int { 1 } }
    func outer() -> Int {
      class B: A {}
      let b = B()
      return b.x()
    }
    """),
    OwnershipCase(name: "nested subclass that shadows a file type", source: """
    struct Inner {}
    struct Outer {
      class Base { fileprivate func x() -> Int { 1 } }
      class Inner: Base {}
      func go(_ i: Inner) -> Int { i.x() }
    }
    """),
    OwnershipCase(name: "class-constrained protocol receiver", source: """
    class Base { fileprivate func x() -> Int { 1 } }
    protocol P where Self: Base {}
    struct U { func go(_ p: any P) -> Int { p.x() } }
    """),
    OwnershipCase(name: "constrained associated type receiver", source: """
    struct Foo { fileprivate func x() -> Int { 1 } }
    func go<T: Sequence>(_ e: T.Element, _ t: T) -> Int where T.Element == Foo { e.x() }
    """),
    OwnershipCase(name: "superclass through a namespaced alias", source: """
    class Base {}
    enum NS {
      class Base { fileprivate func ping() {} }
      typealias Parent = Base
    }
    class Child: NS.Parent {}
    func run(_ c: Child) { c.ping() }
    """),
    OwnershipCase(name: "receiver typed through a namespaced alias", source: """
    struct Kid {}
    enum NS {
      class Base { fileprivate func ping() {} }
      class Kid: Base {}
      typealias Pick = Kid
    }
    func run(_ c: NS.Pick) { c.ping() }
    """),
]

private let usedThroughInheritedUnqualifiedCall: [OwnershipCase] = [
    OwnershipCase(name: "static helper from an external protocol extension", source: """
    import Foundation
    extension Data {
      static func go(_ s: String) -> Int { s.count + mk(1) }
    }
    fileprivate extension Sequence { static func mk(_ n: Int) -> Int { n } }
    """),
    OwnershipCase(name: "overload with the caller's own name", source: """
    import Foundation
    protocol Par { static func parse(from: String) -> Int }
    extension Data: Par {
      static func parse(from: String) -> Int { parse(from: from.count) { 1 } makeMissing: { 2 } }
    }
    fileprivate extension Collection {
      static func parse(from: Int, parse: () -> Int, makeMissing: () -> Int) -> Int { parse() + makeMissing() }
    }
    """),
    OwnershipCase(name: "instance helper from a scanned protocol", source: """
    protocol P {}
    struct A: P { func go(_ s: String) -> Int { s.count + x() + self.y() } }
    fileprivate extension P { func x() -> Int { 1 }; func y() -> Int { 2 } }
    """),
    OwnershipCase(name: "private extension of a scanned protocol", source: """
    protocol P {}
    struct A: P { func go(_ s: String) -> Int { s.count + x() } }
    private extension P { func x() -> Int { 1 } }
    """),
    OwnershipCase(name: "superclass helper from a subclass accessor", source: """
    class Base { fileprivate func x() -> Int { 1 } }
    class Kid: Base { var total: Int { "ab".count + x() } }
    """),
    OwnershipCase(name: "superclass static helper from a property initializer", source: """
    class Base { fileprivate static func x() -> Int { 1 } }
    class Kid: Base { let total: Int = "ab".count + x() }
    """),
    OwnershipCase(name: "outer static helper from a nested type", source: """
    struct Outer {
      fileprivate static func h() -> Int { 1 }
      struct Inner { func go(_ s: String) -> Int { s.count + h() } }
    }
    """),
    OwnershipCase(name: "private outer static helper from a nested type", source: """
    struct Outer {
      private static func h() -> Int { 1 }
      struct Inner { func go(_ s: String) -> Int { s.count + h() } }
    }
    """),
    OwnershipCase(name: "static overload from a stored property initializer", source: """
    struct S {
      private static func x() -> Int { 1 }
      private func x(_ n: Int) -> Int { n }
      let t = x()
      func go() -> Int { x(2) }
    }
    """),
    OwnershipCase(name: "instance overload from a lazy property initializer", source: """
    struct S {
      static func x(_ s: String) -> Int { s.count }
      private func x() -> Int { 1 }
      lazy var t = x()
    }
    """),
    OwnershipCase(name: "method passed as a value", source: """
    protocol P {}
    struct A: P { func go(_ s: [Int]) -> [Int] { s.map(x) } }
    fileprivate extension P { func x(_ n: Int) -> Int { n } }
    """),
]

private let provablyUnused: [OwnershipCase] = [
    OwnershipCase(name: "unrelated value type", source: """
    struct A { fileprivate func x() -> Int { 1 } }
    struct B { func x() -> Int { 2 } }
    struct U { func go(_ b: B) -> Int { b.x() } }
    """, expected: ["A.x@1"]),
    OwnershipCase(name: "unrelated class", source: """
    class A { fileprivate func x() -> Int { 1 } }
    class B { func x() -> Int { 2 } }
    class C: B {}
    struct U { func go(_ c: C) -> Int { c.x() } }
    """, expected: ["A.x@1"]),
    OwnershipCase(name: "extension of a concrete builtin", source: """
    struct B { func x() -> Int { 2 } }
    fileprivate extension String { func x() -> Int { 1 } }
    struct U { func go(_ b: B) -> Int { b.x() } }
    """, expected: ["String.x@2"]),
    OwnershipCase(name: "unqualified call in an unrelated type", source: """
    struct A { fileprivate func x() -> Int { 1 } }
    struct B { func x() -> Int { 2 }; func go(_ s: String) -> Int { s.count + x() } }
    """, expected: ["A.x@1"]),
    OwnershipCase(name: "inherited call with another signature", source: """
    class Base { fileprivate func x(_ n: Int) -> Int { n } }
    class Kid: Base { func x() -> Int { 1 }; func go(_ s: String) -> Int { s.count + x() } }
    """, expected: ["Base.x@1"]),
    OwnershipCase(name: "self-recursion only, without another member access", source: """
    struct A { fileprivate func x(_ n: Int) -> Int { n == 0 ? 0 : x(n - 1) } }
    """, expected: ["A.x@1"]),
    OwnershipCase(name: "static overload called with integer arithmetic", source: """
    struct S {
      private func f(_ n: Int) -> Int { n == 0 ? 0 : f(n - 1) }
      static func f(_ n: Int) -> Int { n }
      func run(_ n: Int) -> Int { S.f(n + 1) }
    }
    """, expected: ["S.f@2"]),
    OwnershipCase(name: "static overload called with string concatenation", source: """
    struct S {
      private func f(_ n: String) -> String { n }
      static func f(_ n: String) -> String { n }
      func run(_ n: String) -> String { S.f("a" + n + "b") }
    }
    """, expected: ["S.f@2"]),
    OwnershipCase(name: "superclass alias that names the outer type", source: """
    class Base { fileprivate func ping() {} }
    enum NS {
      class Base { func ping() {} }
      typealias Parent = Base
    }
    class Child: NS.Parent {}
    func run(_ c: Child) { c.ping() }
    """, expected: ["Base.ping@1"]),
]

@Test("a receiver that can reach the owner keeps the method", arguments: usedThroughOpenReceiver)
func openReceiverKeepsMethod(_ testCase: OwnershipCase) throws {
    #expect(try unusedPrivateMethods(in: testCase.source) == testCase.expected)
}

@Test("an inherited unqualified call keeps the method", arguments: usedThroughInheritedUnqualifiedCall)
func inheritedUnqualifiedCallKeepsMethod(_ testCase: OwnershipCase) throws {
    #expect(try unusedPrivateMethods(in: testCase.source) == testCase.expected)
}

@Test("a call that cannot reach the owner does not keep the method", arguments: provablyUnused)
func unreachableCallReportsMethod(_ testCase: OwnershipCase) throws {
    #expect(try unusedPrivateMethods(in: testCase.source) == testCase.expected)
}
