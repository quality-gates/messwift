import Foundation
import MesswiftCore
import Testing

private func analyzeUnusedSingle(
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

private func analyzeUnusedMulti(
    _ sources: [(path: String, source: String)],
    ruleName: String,
    overrides: [String: String] = [:]
) throws -> [Violation] {
    let rule = try #require(
        RuleCatalog.configuredRule(named: ruleName, propertyOverrides: RuleProperties(overrides))
    )
    let report = Analyzer.analyze(sources: sources, rules: [rule])
    #expect(report.errors.isEmpty, "Unexpected parse errors: \(report.errors)")
    return report.violations
}

@Test func ruleCatalogPresetsAndUnusedCodeMetadata() {
    #expect(RuleCatalog.builtinRulesetNames == ["codesize", "design", "opinionated", "swift", "unusedcode"])
    #expect(RuleCatalog.allEntries.count == 25)

    let codesize = RuleCatalog.defaultRules(for: "codesize")
    let design = RuleCatalog.defaultRules(for: "design")
    let unusedcode = RuleCatalog.defaultRules(for: "unusedcode")
    let swift = RuleCatalog.defaultRules(for: "swift")
    let opinionated = RuleCatalog.defaultRules(for: "opinionated")

    #expect(codesize.count == 13)
    #expect(design.count == 8)
    #expect(unusedcode.count == 4)
    #expect(swift.count == 21)
    #expect(opinionated.count == 4)

    #expect(RuleCatalog.defaultRules(for: "Unused Code Rules").count == 4)
    #expect(RuleCatalog.defaultRules(for: "Swift Rules").count == 21)
    #expect(RuleCatalog.defaultRules(for: "Opinionated Rules").count == 4)

    let expectedUnusedNames: Set<String> = [
        "UnusedPrivateField",
        "UnusedLocalVariable",
        "UnusedPrivateMethod",
        "UnusedFormalParameter",
    ]
    #expect(Set(unusedcode.map(\.descriptor.name)) == expectedUnusedNames)

    let expectedClasses: [String: String] = [
        "UnusedPrivateField": #"PHPMD\Rule\UnusedPrivateField"#,
        "UnusedLocalVariable": #"PHPMD\Rule\UnusedLocalVariable"#,
        "UnusedPrivateMethod": #"PHPMD\Rule\UnusedPrivateMethod"#,
        "UnusedFormalParameter": #"PHPMD\Rule\UnusedFormalParameter"#,
    ]
    for rule in unusedcode {
        #expect(rule.ruleSetName == "Unused Code Rules")
        #expect(rule.priority == 3)
        #expect(rule.descriptor.phpmdClass == expectedClasses[rule.descriptor.name])
        #expect(RuleCatalog.entry(named: rule.descriptor.name)?.descriptor == rule.descriptor)
        #expect(RuleCatalog.entry(named: rule.descriptor.phpmdClass)?.descriptor == rule.descriptor)
    }

    let swiftNames = Set(swift.map(\.descriptor.name))
    let opinionatedNames = Set(opinionated.map(\.descriptor.name))
    let allNames = Set(RuleCatalog.allEntries.map(\.descriptor.name))

    #expect(opinionatedNames == [
        "ExitExpression",
        "CountInLoopExpression",
        "GlobalVariable",
        "UnusedFormalParameter",
    ])
    #expect(swiftNames.isDisjoint(with: opinionatedNames))
    #expect(swiftNames.union(opinionatedNames) == allNames)
}

@Test func unusedPrivateFieldFlagsUnusedAndWriteOnlyAndRespectsReadsAndSynthesis() throws {
    let source = """
    struct Holder {
        private var neverUsed: Int = 0
        private var writeOnlyInInit: Int
        fileprivate var fileWriteOnly: Int
        fileprivate var siblingWriteOnly: Int = 0

        private var readViaSelf: Int = 1
        private var readImplicit: Int = 2
        private var readViaKeyPath: Int = 3
        private var readViaCompound: Int = 4
        private var readInExtension: Int = 5
        private static let staticReadViaSelf: Int = 6
        private static let staticReadViaType: Int = 7
        fileprivate var readBySibling: Int = 8
        fileprivate var keyPathBySibling: Int = 9

        private var computedUnused: Int { 42 }
        internal var internalUnused: Int = 10
        public var publicUnused: Int = 11

        init() {
            self.writeOnlyInInit = 1
            self.fileWriteOnly = 2
        }

        mutating func work() -> Int {
            readViaCompound += 1
            let kp = \\Holder.readViaKeyPath
            return self.readViaSelf
                + readImplicit
                + self[keyPath: kp]
                + readViaCompound
                + Self.staticReadViaSelf
                + Holder.staticReadViaType
        }
    }

    extension Holder {
        func readExtended() -> Int {
            readInExtension
        }
    }

    struct Sibling {
        var neverUsed: Int = 99

        func touch(_ holder: inout Holder) -> Int {
            holder.siblingWriteOnly = 123
            let kp = \\Holder.keyPathBySibling
            return holder.readBySibling + holder[keyPath: kp] + self.neverUsed
        }
    }

    struct EncodableModel: Codable {
        private var id: Int = 1
    }

    struct EquatableModel: Equatable {
        private var token: String = "abc"
    }

    struct HashableModel: Hashable {
        private var hashKey: Int = 7
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(violations.count == 4)

    let byLine = Dictionary(uniqueKeysWithValues: violations.map { ($0.beginLine, $0) })
    #expect(byLine[2]?.description == "Avoid unused private fields such as 'neverUsed'.")
    #expect(byLine[2]?.typeName == "Holder")
    #expect(byLine[3]?.description == "Avoid unused private fields such as 'writeOnlyInInit'.")
    #expect(byLine[4]?.description == "Avoid unused private fields such as 'fileWriteOnly'.")
    #expect(byLine[5]?.description == "Avoid unused private fields such as 'siblingWriteOnly'.")
}

@Test func unusedLocalVariableFlagsWriteOnlyShadowedAndRespectsExceptionsAndForeachOption() throws {
    let source = """
    func sample(_ items: [Int]) -> Int {
        let unusedLet = 1
        var writeOnly = 0
        writeOnly = 2

        let _ = 3

        let readVal = 4
        var compound = 5
        compound += 1

        var captured = 6
        let closure = { captured + 1 }

        var passedInOut = 7
        mutate(&passedInOut)

        let shadowed = 10
        if readVal > 0 {
            let shadowed = 20
            _ = shadowed
        }

        for unusedLoop in items {
            _ = 1
        }

        for usedLoop in items {
            _ = usedLoop
        }

        let skipped = 99

        return readVal + compound + closure() + passedInOut
    }
    """

    let defaultViolations = try analyzeUnusedSingle(source, ruleName: "UnusedLocalVariable")
    #expect(defaultViolations.map(\.description) == [
        "Avoid unused local variables such as 'unusedLet'.",
        "Avoid unused local variables such as 'writeOnly'.",
        "Avoid unused local variables such as 'shadowed'.",
        "Avoid unused local variables such as 'unusedLoop'.",
        "Avoid unused local variables such as 'skipped'.",
    ])
    #expect(defaultViolations.map(\.beginLine) == [2, 3, 18, 24, 32])

    let allowForeachViolations = try analyzeUnusedSingle(
        source,
        ruleName: "UnusedLocalVariable",
        overrides: ["allow-unused-foreach-variables": "true"]
    )
    #expect(allowForeachViolations.map(\.description) == [
        "Avoid unused local variables such as 'unusedLet'.",
        "Avoid unused local variables such as 'writeOnly'.",
        "Avoid unused local variables such as 'shadowed'.",
        "Avoid unused local variables such as 'skipped'.",
    ])

    let exceptionViolations = try analyzeUnusedSingle(
        source,
        ruleName: "UnusedLocalVariable",
        overrides: ["exceptions": "skipped, unusedLet"]
    )
    #expect(exceptionViolations.map(\.description) == [
        "Avoid unused local variables such as 'writeOnly'.",
        "Avoid unused local variables such as 'shadowed'.",
        "Avoid unused local variables such as 'unusedLoop'.",
    ])
}

@Test func unusedPrivateMethodDetectsDeadMethodsAndAllowsAllCallFormsAndProtocolWitnesses() throws {
    let protocolSource = """
    protocol Lifecycle {
        func didAttach()
    }
    """

    let mainSource = """
    class Base {
        func hook() {}
    }

    class Worker: Base, Lifecycle {
        static let initialTable: [Int] = buildTable()

        private func deadPrivate() {}
        fileprivate func deadFilePrivate() {}

        private func calledBare() {}
        private func calledViaSelf() {}
        private static func calledViaSelfType() {}
        private static func calledViaTypeName() {}
        private func usedAsMethodRef(_ x: Int) -> Int { x + 1 }
        private func calledFromExtension() {}
        private static func buildTable() -> [Int] { [1, 2] }
        fileprivate func calledBySibling() {}
        private func didAttach() {}

        public func publicUnused() {}
        func internalUnused() {}
        private init() {}
        override func hook() {}

        func run(_ items: [Int]) -> [Int] {
            calledBare()
            self.calledViaSelf()
            Self.calledViaSelfType()
            Worker.calledViaTypeName()
            return items.map(usedAsMethodRef)
        }
    }

    extension Worker {
        func triggerExtensionCall() {
            calledFromExtension()
        }
    }

    struct Outer {
        struct Inner {
            private static func nestedStatic() {}
            private static func unusedNestedStatic() {}
        }

        func invokeNested() {
            Outer.Inner.nestedStatic()
        }
    }

    struct Sibling {
        func deadPrivate() {}

        func poke(_ worker: Worker) {
            worker.calledBySibling()
            self.deadPrivate()
        }
    }
    """

    let violations = try analyzeUnusedMulti(
        [
            (path: "Sources/Demo/Lifecycle.swift", source: protocolSource),
            (path: "Sources/Demo/Worker.swift", source: mainSource),
        ],
        ruleName: "UnusedPrivateMethod"
    )
    #expect(violations.count == 3)
    #expect(violations.map(\.description) == [
        "Avoid unused private methods such as 'deadPrivate'.",
        "Avoid unused private methods such as 'deadFilePrivate'.",
        "Avoid unused private methods such as 'unusedNestedStatic'.",
    ])
    #expect(violations[0].typeName == "Worker")
    #expect(violations[0].methodName == "deadPrivate")
    #expect(violations[2].typeName == "Outer.Inner")
    #expect(violations[2].methodName == "unusedNestedStatic")
}

@Test func unusedFormalParameterFlagsUnreadAndRespectsWildcardInOutOverridesAndProtocols() throws {
    let source = """
    protocol Service {
        func fetch(id: Int, token: String)
    }

    class Base {
        func handle(event: String) {
            _ = event
        }
    }

    class Child: Base {
        override func handle(event: String) {}
    }

    func check(
        used: Int,
        unused: Int,
        label _: Int,
        _ alsoUnused: String,
        captured: Int,
        outValue: inout Int,
        untouchedInOut: inout Int
    ) -> () -> Int {
        outValue = used
        return { captured }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedFormalParameter")
    #expect(violations.count == 3)
    #expect(violations.map(\.description) == [
        "Avoid unused parameters such as 'unused'.",
        "Avoid unused parameters such as 'alsoUnused'.",
        "Avoid unused parameters such as 'untouchedInOut'.",
    ])
    #expect(violations.map(\.beginLine) == [17, 19, 22])
}

@Test func conditionalCompilationReadsParametersLocalsAndSwitchCases() throws {
    let source = """
    func customAssert(
        _ condition: () -> Bool,
        _ message: () -> String,
        file: String,
        line: UInt
    ) {
        #if ENABLE_ASSERTIONS
        if !condition() {
            abortWith(message(), file: file, line: line)
        }
        #else
        fallback(condition(), message(), file: file, line: line)
        #endif
    }

    func conditionalLocals(_ flag: Bool, _ unused: Int) -> Int {
        #if DEBUG
        let mode = flag ? 1 : 2
        let deadInDebug = 99
        #else
        let mode = flag ? 3 : 4
        #endif
        return mode
    }

    func conditionalSwitch(_ code: Int, _ detail: String) -> String {
        switch code {
        #if os(macOS)
        case 1:
            return detail
        #endif
        default:
            return ""
        }
    }
    """

    let paramViolations = try analyzeUnusedSingle(source, ruleName: "UnusedFormalParameter")
    #expect(paramViolations.map(\.description) == [
        "Avoid unused parameters such as 'unused'.",
    ])

    let localViolations = try analyzeUnusedSingle(source, ruleName: "UnusedLocalVariable")
    #expect(localViolations.map(\.description) == [
        "Avoid unused local variables such as 'deadInDebug'.",
    ])
}

@Test func weakSelfClosuresAndPrivateClosurePropertiesAreTrackedAsUsed() throws {
    let source = """
    final class Controller {
        private var count: Int = 0
        private var forcedCount: Int = 0
        private let onTick: () -> Void
        private let onFinish: () -> Void
        private var onOptional: (() -> Void)?
        private let deadClosure: () -> Void

        init(onTick: @escaping () -> Void, onFinish: @escaping () -> Void, deadClosure: @escaping () -> Void) {
            self.onTick = onTick
            self.onFinish = onFinish
            self.deadClosure = deadClosure
        }

        func schedule() -> () -> Int {
            return { [weak self] in
                self?.refresh()
                self?.onOptional?()
                return (self?.count ?? 0) + self!.forcedCount
            }
        }

        func scheduleWithGuardSelf() -> () -> Void {
            return { [weak self] in
                guard let self else { return }
                self.finish()
            }
        }

        private func refresh() {
            onTick()
        }

        private func finish() {
            self.onFinish()
        }
    }
    """

    let fieldViolations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(fieldViolations.map(\.description) == [
        "Avoid unused private fields such as 'deadClosure'.",
    ])

    let methodViolations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(methodViolations.isEmpty)

    let localViolations = try analyzeUnusedSingle(source, ruleName: "UnusedLocalVariable")
    #expect(localViolations.isEmpty)
}

@Test func implicitCatchErrorShadowsOuterBindingsAndSwitchAlternativesDeduplicate() throws {
    let source = """
    enum Event {
        case first(Int)
        case second(Int)
        case empty
    }

    func handleBareCatch(error: String) {
        do {
            try performWork()
        } catch {
            log(error)
        }

        do {
            try performWork()
        } catch {}
    }

    func handlePatternedCatch(error: String) {
        let localError = "outer"
        do {
            try performWork()
        } catch is MyError {
            log(error)
        } catch _ {
            log(localError)
        }
    }

    func handleCatchOuterLocal() {
        let error = "unused outer"
        do {
            try performWork()
        } catch {
            log(error)
        }
    }

    func handlePatternedCatchOuterLocal() {
        let error = "used outer"
        do {
            try performWork()
        } catch MyError.failed {
            log(error)
        }
    }

    func handleSwitch(_ event: Event) -> Int {
        switch event {
        case .first(let value), .second(let value):
            return value
        case .empty:
            return 0
        }
    }

    func handleSwitchUnused(_ event: Event) -> Int {
        switch event {
        case .first(let unused), .second(let unused):
            return 0
        case .empty:
            return 0
        }
    }
    """

    let paramViolations = try analyzeUnusedSingle(source, ruleName: "UnusedFormalParameter")
    #expect(paramViolations.map(\.description) == [
        "Avoid unused parameters such as 'error'.",
    ])
    #expect(paramViolations.map(\.functionName) == ["handleBareCatch"])

    let localViolations = try analyzeUnusedSingle(source, ruleName: "UnusedLocalVariable")
    #expect(localViolations.map(\.description) == [
        "Avoid unused local variables such as 'error'.",
        "Avoid unused local variables such as 'unused'.",
    ])
    #expect(localViolations.map(\.functionName) == ["handleCatchOuterLocal", "handleSwitchUnused"])
}

@Test func subscriptAndComputedPropertyAccessorsIsolateScopesAndReportRealLines() throws {
    let source = """
    struct Grid {
        private var storage: [Int] = [0, 1, 2]
        private var observerBacking: Int = 0

        subscript(index: Int) -> Int {
            get {
                let offset = index
                return storage[offset]
            }
            set {
                let offset = index
                let deadInSetter = 1
                storage[offset] = newValue
            }
        }

        var observed: Int {
            get {
                let readLocal = observerBacking
                let deadInGetter = 2
                return readLocal
            }
            set {
                observerBacking = newValue
            }
        }

        var tracked: Int = 0 {
            willSet {
                _ = newValue
            }
            didSet {
                _ = oldValue
            }
        }
    }
    """

    let fieldViolations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(fieldViolations.isEmpty)

    let paramViolations = try analyzeUnusedSingle(source, ruleName: "UnusedFormalParameter")
    #expect(paramViolations.isEmpty)

    let localViolations = try analyzeUnusedSingle(source, ruleName: "UnusedLocalVariable")
    #expect(localViolations.map(\.description) == [
        "Avoid unused local variables such as 'deadInSetter'.",
        "Avoid unused local variables such as 'deadInGetter'.",
    ])
    #expect(localViolations.map(\.beginLine) == [12, 20])
}

@Test func protocolWitnessMatchingOnlyExemptsConformingTypesInSameModule() throws {
    let source = """
    protocol BaseHandler {
        func handle()
    }

    protocol SubHandler: BaseHandler {}

    struct Conforming: BaseHandler {
        private func handle() {}
    }

    struct IndirectConforming: SubHandler {
        private func handle() {}
    }

    struct Unrelated {
        private func handle() {}
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(violations.count == 1)
    #expect(violations[0].typeName == "Unrelated")
    #expect(violations[0].methodName == "handle")
    #expect(violations[0].description == "Avoid unused private methods such as 'handle'.")
}

@Test func ifConfigWithoutElsePreservesOuterParameterAndLocalReads() throws {
    let source = """
    func example(_ x: Int) -> Int {
        #if DEBUG
        let x = 1
        #endif
        return x
    }

    func shadowedByBothBranches(_ y: Int) -> Int {
        #if DEBUG
        let y = 1
        #else
        let y = 2
        #endif
        return y
    }
    """

    let paramViolations = try analyzeUnusedSingle(source, ruleName: "UnusedFormalParameter")
    #expect(paramViolations.map(\.description) == [
        "Avoid unused parameters such as 'y'.",
    ])

    let localViolations = try analyzeUnusedSingle(source, ruleName: "UnusedLocalVariable")
    #expect(localViolations.isEmpty)
}

@Test func extensionFieldReportsDeclaringFileAndIsolatesFileprivateLookup() throws {
    let fileA = """
    struct Foo {}

    struct Unrelated {
        var dead: Int = 1
        func readDead() -> Int { dead }
    }
    """
    let fileB = """
    private extension Foo {
        static let dead = 1
        static let usedInB = 2
    }

    struct HelperInB {
        func readUsed() -> Int { Foo.usedInB }
    }
    """

    let violations = try analyzeUnusedMulti(
        [
            (path: "Sources/Demo/A.swift", source: fileA),
            (path: "Sources/Demo/B.swift", source: fileB),
        ],
        ruleName: "UnusedPrivateField"
    )
    #expect(violations.count == 1)
    #expect(violations[0].file == "Sources/Demo/B.swift")
    #expect(violations[0].beginLine == 2)
    #expect(violations[0].description == "Avoid unused private fields such as 'dead'.")
}

@Test func sameNamedMethodCallDoesNotMarkUnusedPrivateFieldAsUsed() throws {
    let source = """
    struct Example {
        private let size = 0
        private let callback: () -> Void

        init(callback: @escaping () -> Void) {
            self.callback = callback
        }

        func size(_ n: Int) -> Int { n }

        func run() -> Int {
            callback()
            return size(1)
        }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(violations.count == 1)
    #expect(violations[0].beginLine == 2)
    #expect(violations[0].description == "Avoid unused private fields such as 'size'.")
}

@Test func qualifiedProtocolConformanceDoesNotMatchTopLevelProtocolName() throws {
    let source = """
    protocol P {
        func dead()
    }

    enum Namespace {
        protocol P {}
        protocol Q {
            func live()
        }
    }

    struct Example: Namespace.P {
        private func dead() {}
    }

    struct Conforming: Namespace.Q {
        private func live() {}
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(violations.count == 1)
    #expect(violations[0].typeName == "Example")
    #expect(violations[0].methodName == "dead")
    #expect(violations[0].description == "Avoid unused private methods such as 'dead'.")
}

@Test func invokedPrivateClosurePropertySharingOverloadedMethodNameIsUsed() throws {
    let source = """
    struct Example {
        private let size: (Int) -> Int = { $0 * 2 }

        func size(_ a: Int, _ b: Int) -> Int {
            a + b
        }

        func run() -> Int {
            size(3) + size(1, 2)
        }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(violations.isEmpty)
}

@Test func fileprivateNonCallableFieldIsNotMaskedBySameFileMethodCall() throws {
    let source = """
    struct Example {
        fileprivate let size = 0

        func size(_ n: Int) -> Int { n }
    }

    struct Caller {
        func run(_ example: Example) -> Int {
            example.size(1)
        }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(violations.count == 1)
    #expect(violations[0].beginLine == 2)
    #expect(violations[0].description == "Avoid unused private fields such as 'size'.")
}

@Test func sameModuleQualifiedProtocolConformanceResolvesWitness() throws {
    let source = """
    protocol P {
        func witness()
    }

    struct Example: Demo.P {
        private func witness() {}
    }
    """

    let violations = try analyzeUnusedSingle(
        source,
        ruleName: "UnusedPrivateMethod",
        path: "Sources/Demo/App.swift"
    )
    #expect(violations.isEmpty)
}

@Test func invokedTypealiasClosurePrivateAndFileprivateFieldsAreTrackedAsUsed() throws {
    let source = """
    typealias Handler = () -> Void

    struct Runner {
        private let work: Handler
        fileprivate let notify: Handler

        init(work: @escaping Handler, notify: @escaping Handler) {
            self.work = work
            self.notify = notify
        }

        func run() {
            work()
        }
    }

    struct Coordinator {
        func trigger(_ runner: Runner) {
            runner.notify()
        }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(violations.isEmpty)
}

@Test func invokedTypealiasClosurePropertySharingOverloadedMethodNameIsUsed() throws {
    let source = """
    typealias Handler = () -> Void
    typealias ChainedHandler = Handler?

    struct S {
        private let work: Handler
        private let chained: ChainedHandler

        init(work: @escaping Handler, chained: ChainedHandler) {
            self.work = work
            self.chained = chained
        }

        func work(_ x: Int) -> Int { x }
        func chained(_ x: Int) -> Int { x }

        func run() -> Int {
            work()
            chained?()
            return work(1) + chained(2)
        }
    }

    struct NestedAliasOwner {
        typealias Action = () -> Void
        private let perform: Action

        init(perform: @escaping Action) {
            self.perform = perform
        }

        func perform(_ x: Int) -> Int { x }

        func go() -> Int {
            perform()
            return perform(1)
        }
    }

    struct ShadowedNonCallableAlias {
        typealias Handler = Int
        private let dead: Handler = 0

        func dead(_ x: Int) -> Int { x }

        func go() -> Int {
            dead(1)
        }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(violations.count == 1)
    #expect(violations[0].typeName == "ShadowedNonCallableAlias")
    #expect(violations[0].description == "Avoid unused private fields such as 'dead'.")
}

@Test func fileprivateNonCallableFieldIsNotMaskedByUnrelatedSameFileMethodCall() throws {
    let source = """
    struct A {
        fileprivate let foo = 0
    }

    struct B {
        func foo() {}

        func go() {
            self.foo()
        }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(violations.count == 1)
    #expect(violations[0].typeName == "A")
    #expect(violations[0].beginLine == 2)
    #expect(violations[0].description == "Avoid unused private fields such as 'foo'.")
}

@Test func privateClosureTypealiasDoesNotBleedAcrossFilesAndOptionalGenericUnwraps() throws {
    let fileA = """
    private typealias Handler = () -> Void

    struct UsesClosure {
        private let work: Optional<Handler>

        init(work: Swift.Optional<Handler>) {
            self.work = work
        }

        func work(_ x: Int) -> Int { x }

        func run() -> Int {
            work?()
            return work(1)
        }
    }
    """
    let fileB = """
    private typealias Handler = Int

    struct DeadIntField {
        fileprivate let work: Handler = 0
    }

    struct UnrelatedCaller {
        func work() {}

        func run() {
            self.work()
        }
    }
    """

    let rule = try #require(RuleCatalog.configuredRule(named: "UnusedPrivateField"))
    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Demo/A.swift", source: fileA),
            (path: "Sources/Demo/B.swift", source: fileB),
        ],
        rules: [rule]
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.count == 1)
    #expect(report.violations[0].file == "Sources/Demo/B.swift")
    #expect(report.violations[0].typeName == "DeadIntField")
    #expect(report.violations[0].description == "Avoid unused private fields such as 'work'.")
}

@Test func privateStructNestedAliasAndCrossFileAliasTargetScopeStayIsolated() throws {
    let fileA = """
    typealias Count = Int

    private struct Helper {
        typealias Handler = () -> Void
    }
    """
    let fileB = """
    private typealias Int = () -> Void

    private struct Helper {
        typealias Handler = Swift.Int
        private let dead: Handler = 0
        func dead(_ x: Swift.Int) -> Swift.Int { x }
        func run() -> Swift.Int { dead(1) }
    }

    struct Counter {
        private let total: Count = 0
        func total(_ x: Swift.Int) -> Swift.Int { x }
        func run() -> Swift.Int { total(1) }
    }
    """

    let rule = try #require(RuleCatalog.configuredRule(named: "UnusedPrivateField"))
    let pairs = [
        [(path: "Sources/Demo/A.swift", source: fileA), (path: "Sources/Demo/B.swift", source: fileB)],
        [(path: "Sources/Demo/B.swift", source: fileB), (path: "Sources/Demo/A.swift", source: fileA)],
    ]
    for sources in pairs {
        let report = Analyzer.analyze(sources: sources, rules: [rule])
        #expect(report.errors.isEmpty)
        #expect(report.violations.count == 2)
        #expect(report.violations.map(\.typeName) == ["Helper", "Counter"])
    }
}

@Test func backtickEscapedIdentifiersMatchUnescapedMemberAccessAndStillFlagUnused() throws {
    let source = """
    struct Escaped {
        private let `default` = 1
        private let `import` = 2
        private let `switch` = 3

        private func `return`() -> Int { self.default + self.`import` }
        private func `continue`() -> Int { 4 }
        private func `break`() -> Int { 5 }

        func run(_ `in`: Int, _ `for`: Int) -> Int {
            let `class` = `in`
            let `case` = 9
            return self.return() + self.`continue`() + `class`
        }
    }
    """

    let fieldViolations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(fieldViolations.map(\.description) == [
        "Avoid unused private fields such as 'switch'.",
    ])

    let methodViolations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(methodViolations.map(\.description) == [
        "Avoid unused private methods such as 'break'.",
    ])

    let localViolations = try analyzeUnusedSingle(source, ruleName: "UnusedLocalVariable")
    #expect(localViolations.map(\.description) == [
        "Avoid unused local variables such as 'case'.",
    ])

    let paramViolations = try analyzeUnusedSingle(source, ruleName: "UnusedFormalParameter")
    #expect(paramViolations.map(\.description) == [
        "Avoid unused parameters such as 'for'.",
    ])
}

@Test func propertyWrapperProjectedAndBackingReadsMarkPrivateFieldUsedWithoutMaskingPlainFields() throws {
    let source = """
    @propertyWrapper
    struct Box<T> {
        var wrappedValue: T
        var projectedValue: T { wrappedValue }
    }

    struct ViewModel {
        @Box private var count = 0
        @Box private var flag = false
        @Box private var selfProjected = 1
        @Box private var selfBacking = 2
        @Box private var deadWrapped = 3

        private var plain = 0
        private var _plain = 1

        @MainActor private var actorOnly = 0
        private var _actorOnly = 2

        func readProjected() -> Int { $count + self.$selfProjected }
        func readBacking() -> (Box<Bool>, Box<Int>) { (_flag, self._selfBacking) }
        func readUnrelatedUnderscore() -> Int { _plain + _actorOnly }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(violations.map(\.description) == [
        "Avoid unused private fields such as 'deadWrapped'.",
        "Avoid unused private fields such as 'plain'.",
        "Avoid unused private fields such as 'actorOnly'.",
    ])
    #expect(violations.map(\.beginLine) == [12, 14, 17])
}

@Test func switchFallthroughTransfersBindingsAcrossCasesAndStillFlagsUnreadChains() throws {
    let source = """
    enum Token {
        case a(String)
        case b(String)
        case c(String)
        case pair(String, Int)
        case other
    }

    func directFallthrough(_ token: Token) -> String {
        switch token {
        case .a(let text):
            fallthrough
        case .b(let text):
            return text
        default:
            return ""
        }
    }

    func chainedAndMultiPattern(_ token: Token) -> String {
        switch token {
        case .a(let text), .b(let text):
            fallthrough
        case .c(let text) where !text.isEmpty:
            return text
        default:
            return ""
        }
    }

    func unreadChain(_ token: Token) -> Int {
        switch token {
        case .a(let dead):
            fallthrough
        case .b(let dead):
            return 1
        default:
            return 0
        }
    }

    func fallthroughToDefault(_ token: Token) -> Int {
        switch token {
        case .a(let orphaned):
            fallthrough
        default:
            return 0
        }
    }

    func nestedSwitchDoesNotLeakFallthrough(_ outer: Token, _ inner: Token) -> Int {
        switch outer {
        case .a(let outerDead):
            switch inner {
            case .a:
                fallthrough
            default:
                break
            }
        case .b(let outerDead):
            return outerDead.count
        default:
            break
        }
        return 0
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedLocalVariable")
    #expect(violations.map(\.description) == [
        "Avoid unused local variables such as 'dead'.",
        "Avoid unused local variables such as 'dead'.",
        "Avoid unused local variables such as 'orphaned'.",
        "Avoid unused local variables such as 'outerDead'.",
    ])
    #expect(violations.map(\.functionName) == [
        "unreadChain",
        "unreadChain",
        "fallthroughToDefault",
        "nestedSwitchDoesNotLeakFallthrough",
    ])
}

@Test func unusedPrivateMethodFlagsUnreachableSelfRecursiveMethodsAndKeepsReachableAndOverloadedClean() throws {
    let source = """
    struct RecursionCheck {
        private func deadDirect(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return deadDirect(n - 1)
        }

        private func deadSelfCall(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return self.deadSelfCall(n - 1)
        }

        private static func deadTypeCall(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return RecursionCheck.deadTypeCall(n - 1)
        }

        private func deadSelfRef() -> Int {
            let fn = deadSelfRef
            _ = fn
            return 0
        }

        fileprivate func deadFilePrivateRecursive(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return deadFilePrivateRecursive(n - 1)
        }

        private func reachableRecursive(_ n: Int) -> Int {
            if n <= 0 { return 1 }
            return n * reachableRecursive(n - 1)
        }

        private func overloaded(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return overloaded(n - 1)
        }

        func overloaded() -> Int {
            overloaded(3)
        }

        func publicEntry() -> Int {
            reachableRecursive(5)
        }
    }
    """

    let violations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(violations.map(\.description) == [
        "Avoid unused private methods such as 'deadDirect'.",
        "Avoid unused private methods such as 'deadSelfCall'.",
        "Avoid unused private methods such as 'deadTypeCall'.",
        "Avoid unused private methods such as 'deadSelfRef'.",
        "Avoid unused private methods such as 'deadFilePrivateRecursive'.",
    ])
    #expect(violations.map(\.beginLine) == [2, 7, 12, 17, 23])
}

@Test func privateMembersAccessedOnOtherSameTypeInstancesAreUsedWithoutMaskingUnrelatedTypes() throws {
    let source = """
    struct Pair {
        private let secret: Int
        private var writeOnly: Int = 0
        private let optSecret: Int = 1
        private let deadField: Int = 2

        init(secret: Int) { self.secret = secret }

        private func helper() -> Int { 1 }
        private func optHelper() -> Int { 2 }
        private func copyChainHelper() -> Int { 3 }
        private func deadMethod() -> Int { 4 }

        static func equal(_ lhs: Pair, _ rhs: Pair) -> Bool {
            lhs.secret == rhs.secret && lhs.helper() == rhs.helper()
        }

        static func mutateOnly(_ target: inout Pair) {
            target.writeOnly = 9
        }

        func inspectOptional(_ other: Pair?) -> Int {
            (other?.optSecret ?? 0) + (other?.optHelper() ?? 0)
        }

        func viaCopyChain() -> Int {
            let first = self
            let second = first
            return second.copyChainHelper()
        }
    }

    struct Stats {
        private var count: Int = 0
        private func first() -> Int { 0 }

        func measure(_ items: [Int]) -> Int {
            items.count + (items.first ?? 0)
        }
    }

    struct Unrelated {
        var deadField: Int = 10
        func deadMethod() -> Int { 20 }
        func run() -> Int { self.deadField + self.deadMethod() }
    }
    """

    let fieldViolations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    #expect(fieldViolations.map(\.description) == [
        "Avoid unused private fields such as 'writeOnly'.",
        "Avoid unused private fields such as 'deadField'.",
        "Avoid unused private fields such as 'count'.",
    ])

    let methodViolations = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(methodViolations.map(\.description) == [
        "Avoid unused private methods such as 'deadMethod'.",
        "Avoid unused private methods such as 'first'.",
    ])
}

@Test func privateUsesIncludeInferredReceiversAndNestedExtensions() throws {
    let source = """
    struct Outer {
        struct Inner {}
        private let value = 1
        private func helper() -> Int { 2 }
        private let label = 3
        private func score() -> Int { 4 }
    }
    extension Outer.Inner {
        func read(_ all: [Outer]) -> Int {
            let item = all[0]
            return item.value + item.helper()
        }
    }
    extension Outer {
        func totals(_ all: [Outer]) -> [Int] { all.map { $0.label + $0.score() } }
    }
    """
    for rule in ["UnusedPrivateField", "UnusedPrivateMethod"] {
        let violations = try analyzeUnusedSingle(source, ruleName: rule)
        #expect(violations.isEmpty)
    }
}

@Test func unrelatedReceiversDoNotUsePrivateMembers() throws {
    let source = #"""
    enum Status { case unknown }
    struct Other { let count = 1; let value = 2; func helper() -> Int { 3 } }
    struct Owner {
        private let count = 0
        private let value = 0
        private func helper() -> Int { 0 }
        private func unknown() {}
        let other: Other
        let items: [Int]
        let maybe: Other?
        func read() -> Int {
            items.count + (other).count + (self.other).helper() + other[keyPath: \Other.value]
        }
        func optional() -> Int {
            (maybe?.count ?? 0) + (self.maybe?.helper() ?? 0)
        }
        func status() -> Status { .unknown }
    }
    """#
    let fields = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    let methods = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(fields.map(\.beginLine) == [4, 5])
    #expect(methods.map(\.methodName) == ["helper", "unknown"])
}

@Test func shadowedNamesDoNotRescueUnusedOuterMembers() throws {
    let source = """
    struct Outer {
        private let value = 1
        private static func helper() { helper() }
        struct Inner {
            func helper() {}
            func run() { self.helper() }
        }
        func read() -> Int {
            struct Outer { let value = 0 }
            let local = Outer()
            return local.value
        }
    }
    """
    let fields = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateField")
    let methods = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(fields.map(\.beginLine) == [2])
    #expect(methods.map(\.beginLine) == [3])
}

@Test func nestedInheritedMembersShadowOuterStaticHelpers() throws {
    let source = """
    class Base { func helper() {} }
    class Mid: Base {}
    struct Outer {
        private static func helper(_ x: Int) { _ = x }
        private static func used() {}
        class Inner: Mid {
            func run() { self.helper(); used() }
        }
    }
    """
    let methods = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(methods.map(\.methodName) == ["helper"])
}

@Test func concreteProtocolExtensionHelpersAreCheckedForUse() throws {
    let source = """
    protocol Shape {
        var side: Int { get }
        func area() -> Int
    }
    extension Shape {
        fileprivate func neverCalled() -> Int { side }
        private func internalHelper() -> Int { side * side }
        fileprivate func calledByConformer() -> Int { internalHelper() }
        func area() -> Int { internalHelper() }
    }
    struct Square: Shape {
        let side: Int
        func read() -> Int { calledByConformer() }
    }
    """
    let findings = try analyzeUnusedSingle(source, ruleName: "UnusedPrivateMethod")
    #expect(findings.map(\.methodName) == ["neverCalled"])
}

@Test func factoryReceiverRequiresAnUnambiguousFreeFunction() throws {
    func findings(_ factory: String, member: String = "", local: String = "") throws -> [String] {
        let source = """
        struct Other {
            let value = 1
            func helper() -> Int { 2 }
        }
        struct Owner {
            private let value = 0
            private func helper() -> Int { 0 }
            \(member)
            func read() -> Int {
                \(local)
                let item = makeOther()
                return item.value + item.helper()
            }
        }
        \(factory)
        """
        return try ["UnusedPrivateField", "UnusedPrivateMethod"].flatMap { rule in
            try analyzeUnusedSingle(source, ruleName: rule).map(\.rule)
        }
    }
    let other = "func makeOther() -> Other { Other() }"
    let owner = "func makeOther() -> Owner { Owner() }"
    #expect(try findings(other) == ["UnusedPrivateField", "UnusedPrivateMethod"])
    #expect(try findings(owner).isEmpty)
    #expect(try findings(other, local: owner).isEmpty)
    #expect(try findings(other, member: owner).isEmpty)
    #expect(try findings(other, local: "let makeOther = { Owner() }").isEmpty)
    #expect(try findings(other + "\nfunc makeOther(_ n: Int) -> Owner { Owner() }").isEmpty)
}

@Test func incompatibleFileFactoryDoesNotOverrideExternalOverload() throws {
    let source = """
    struct Other { func helper() {} }
    func makeOther(_ n: Int) -> Other { Other() }
    struct Owner {
        private func helper() {}
        func read() { makeOther().helper() }
    }
    """
    let results = try analyzeUnusedMulti([
        (path: "Sources/Demo/Owner.swift", source: source),
        (path: "Sources/Demo/Factory.swift", source: "func makeOther() -> Owner { Owner() }")
    ], ruleName: "UnusedPrivateMethod")
    #expect(results.isEmpty)
}

@Test func onlyVisibleInheritedNamesShadowOuterStaticCalls() throws {
    func unused(_ member: String, call: String, separateFile: Bool = false) throws -> [String] {
        let base = "class Base { \(member); func invoke() { h() } }"
        let outer = """
        class Mid: Base {}
        struct Outer {
            private static func h(_ x: Int) { _ = x }
            class Inner: Mid { func go() { \(call) } }
        }
        """
        var sources = [(path: "Sources/Demo/Outer.swift", source: outer)]
        if separateFile {
            sources.append((path: "Sources/Demo/Base.swift", source: base))
        } else {
            sources[0].source = base + "\n" + outer
        }
        return try analyzeUnusedMulti(sources, ruleName: "UnusedPrivateMethod").map(\.typeName)
    }
    for member in ["func h() {}", "let h: () -> Void = {}"] {
        #expect(try unused("private " + member, call: "h(1)").isEmpty)
        #expect(try unused("fileprivate " + member, call: "h(1)", separateFile: true).isEmpty)
        #expect(try unused("fileprivate " + member, call: "h()") == ["Outer"])
        #expect(try unused(member, call: "h()", separateFile: true) == ["Outer"])
    }
}
