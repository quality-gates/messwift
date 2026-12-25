import Foundation
import MesswiftCore
import Testing

private func makeNegTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("messwift-neg-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func cliReturnsProcessingErrorForNonUTF8SwiftAcrossFormats() throws {
    let dir = try makeNegTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let badUTF8 = dir.appendingPathComponent("BadUTF8.swift")
    try Data([0x66, 0x75, 0x6E, 0x63, 0x20, 0x66, 0x28, 0x29, 0x20, 0x7B, 0xFF, 0xFE, 0x7D, 0x0A]).write(to: badUTF8)
    for format in ["text", "json", "sarif"] {
        let result = CommandLineTool.execute(arguments: [badUTF8.path, format, "design"])
        #expect(result.exitCode == CLIExitCode.processingError)
        #expect(!result.stdout.isEmpty)
    }
}

@Test func cliParsesUTF8BOMFileAndReportsViolations() throws {
    let dir = try makeNegTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let bomFile = dir.appendingPathComponent("BOM.swift")
    var bomBytes = Data([0xEF, 0xBB, 0xBF])
    bomBytes.append(Data("func f() { print(1) }\n".utf8))
    try bomBytes.write(to: bomFile)

    let bomResult = CommandLineTool.execute(arguments: [bomFile.path, "text", "design"])
    let bomOut = try #require(String(data: bomResult.stdout, encoding: .utf8))
    #expect(bomResult.exitCode == CLIExitCode.violation)
    #expect(bomOut.contains("DevelopmentCodeFragment"))
}

@Test func cliTerminatesCleanlyOnSymlinkLoopsAndDanglingSymlinks() throws {
    let dir = try makeNegTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let loopRoot = dir.appendingPathComponent("loop-root", isDirectory: true)
    let subDir = loopRoot.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    try Data("func ok() {}\n".utf8).write(to: subDir.appendingPathComponent("Clean.swift"))
    try FileManager.default.createSymbolicLink(at: subDir.appendingPathComponent("back"), withDestinationURL: loopRoot)
    try FileManager.default.createSymbolicLink(
        at: subDir.appendingPathComponent("dangling.swift"),
        withDestinationURL: dir.appendingPathComponent("does-not-exist.swift")
    )

    let loopResult = CommandLineTool.execute(arguments: [loopRoot.path, "text", "swift"])
    #expect(loopResult.exitCode == CLIExitCode.success)
}

@Test func cliFailsCleanlyWhenReportFileTargetsExistingDirectory() throws {
    let dir = try makeNegTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let sample = dir.appendingPathComponent("Sample.swift")
    try Data("func f() { print(1) }\n".utf8).write(to: sample)
    let existingDir = dir.appendingPathComponent("existing-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)

    let result = CommandLineTool.execute(arguments: [sample.path, "json", "design", "--reportfile", existingDir.path])
    #expect(result.exitCode == CLIExitCode.error)
    #expect(!result.stderr.isEmpty)
}

@Test func cliAppliesReferencedExcludePatternsWithGlobMetacharactersEndToEnd() throws {
    let dir = try makeNegTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let xmlRoot = dir.appendingPathComponent("xml-root", isDirectory: true)
    let genDir = xmlRoot.appendingPathComponent("weird[1](a)+dir", isDirectory: true)
    try FileManager.default.createDirectory(at: genDir, withIntermediateDirectories: true)
    try Data("func generated() { print(1) }\n".utf8).write(to: genDir.appendingPathComponent("Auto.swift"))

    let innerXML = dir.appendingPathComponent("inner.xml")
    try Data(
        """
        <ruleset name="Inner">
          <exclude-pattern>**/*weird[1](a)+dir*/**</exclude-pattern>
          <rule ref="rulesets/design.xml/DevelopmentCodeFragment"/>
        </ruleset>
        """.utf8
    ).write(to: innerXML)

    let outerXML = dir.appendingPathComponent("outer.xml")
    try Data(
        """
        <ruleset name="Outer">
          <rule ref="inner.xml"/>
        </ruleset>
        """.utf8
    ).write(to: outerXML)

    let xmlResult = CommandLineTool.execute(arguments: [xmlRoot.path, "text", outerXML.path])
    #expect(xmlResult.exitCode == CLIExitCode.success)
    #expect(xmlResult.stdout.isEmpty)

    let topLevelSingle = CommandLineTool.execute(
        arguments: [xmlRoot.path, "text", "\(innerXML.path)/DevelopmentCodeFragment"]
    )
    #expect(topLevelSingle.exitCode == CLIExitCode.success)
    #expect(topLevelSingle.stdout.isEmpty)

    let topLevelOuterSingle = CommandLineTool.execute(
        arguments: [xmlRoot.path, "text", "\(outerXML.path)/DevelopmentCodeFragment"]
    )
    #expect(topLevelOuterSingle.exitCode == CLIExitCode.success)
    #expect(topLevelOuterSingle.stdout.isEmpty)
}

@Test func cliRejectsInvalidFlagsPrioritiesFormatsAndMissingPaths() throws {
    let dir = try makeNegTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let sample = dir.appendingPathComponent("Sample.swift")
    try Data("func ok() {}\n".utf8).write(to: sample)

    let badInvocations: [[String]] = [
        [],
        [sample.path, "text"],
        [sample.path, "unknownfmt", "design"],
        [sample.path, "text", "design", "--unknown-flag"],
        [sample.path, "text", "design", "--minimumpriority", "-1"],
        [sample.path, "text", "design", "--maximumpriority", "abc"],
        [sample.path, "text", "design", "--reportfile"],
        [dir.appendingPathComponent("no-such-file.swift").path, "text", "design"],
    ]
    for args in badInvocations {
        let res = CommandLineTool.execute(arguments: args)
        #expect(res.exitCode == CLIExitCode.error, "Expected exit 1 for args: \(args)")
        #expect(!res.stderr.isEmpty)
    }
}

@Test func negativeSwiftInteractionsPreventFalsePositivesAndFalseNegatives() throws {
    let source = """
    @propertyWrapper
    struct _Box<T> {
        var wrappedValue: T
        var projectedValue: T { wrappedValue }
    }

    @propertyWrapper
    struct customWrapper<T> {
        var wrappedValue: T
    }

    struct Combined {
        @_Box private var `default` = 1
        @customWrapper private var lowerWrapped = 2
        private let peerVal: Int
        private var writeOnlyPeer: Int = 0
        private func `return`() -> Int { self.default }
        private func deadSelfOnly(_ n: Int) -> Int {
            n <= 0 ? 0 : (self.deadSelfOnly)(n - 1)
        }

        init(peerVal: Int) { self.peerVal = peerVal }

        static func compare(_ lhs: Combined, _ rhs: inout Combined) -> Bool {
            rhs.writeOnlyPeer = 9
            return (lhs).peerVal == (rhs).peerVal && (lhs).return() == (rhs).return()
        }

        func readWrapped() -> Int {
            (self).$default + _lowerWrapped.wrappedValue
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/Combined.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map(\.rule) == ["UnusedPrivateField", "UnusedPrivateMethod"])
    #expect(report.violations.map(\.description) == [
        "Avoid unused private fields such as 'writeOnlyPeer'.",
        "Avoid unused private methods such as 'deadSelfOnly'.",
    ])
}

@Test func nestedFunctionsInheritEnclosingMethodGuardAndClosureShadows() throws {
    let source = """
    struct Logger {
        func print(_ s: Int) { _ = s }
        func run() {
            func inner() { print(1) }
            inner()
        }
    }

    func capturedInNested(print: (Int) -> Void, exit: (Int) -> Void) {
        func inner() {
            print(1)
            exit(0)
        }
        inner()
    }

    func guardBoundShadowInNested(_ callback: ((Int) -> Void)?) {
        guard let print = callback else { return }
        func inner() { print(1) }
        inner()
    }

    func closureShadowInNested(_ runner: (((Int) -> Void) -> Void) -> Void) {
        runner { print in
            func inner() { print(1) }
            inner()
        }
    }

    func forwardNestedPrint() {
        print(1)
        func print(_ n: Int) { _ = n }
    }

    func guardInNestedDoesNotMarkOuterRead(_ x: Int, _ y: Int?) {
        func inner() {
            guard let x = y else { return }
            _ = x
        }
        inner()
    }
    """

    let loaded = try RulesetLoader.load(spec: "design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/NestedShadows.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map(\.rule) == ["UnusedFormalParameter"])
    #expect(report.violations.map(\.description) == ["Avoid unused parameters such as 'x'."])
}

@Test func sameTypeTrackingRespectsClosureLoopAndNestedParameterShadowing() throws {
    let source = """
    struct ShadowedSameType {
        private let dead = 0
        private let deadLoop = 1
        private let used = 2

        func closureAndLoopShadow(
            _ other: ShadowedSameType,
            _ items: [Int],
            _ fn: (Int) -> Int,
            _ fn2: (ShadowedSameType) -> Int
        ) -> Int {
            _ = other
            for other in items {
                _ = other.deadLoop
            }
            let a = fn(0)
            let closure: (Int) -> Int = { other in other.dead }
            let typed: (ShadowedSameType) -> Int = { (peer: ShadowedSameType) in peer.used }
            return a + closure(1) + fn2(self) + typed(self)
        }
    }

    struct TypedNestedPeer {
        private let token = 0
        func run() -> Int {
            func f(_ other: TypedNestedPeer) -> Int { other.token }
            return f(self)
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/SameTypeShadows.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map(\.description) == [
        "Avoid unused private fields such as 'dead'.",
        "Avoid unused private fields such as 'deadLoop'.",
    ])
}

@Test func guardAndIfElseBranchesDoNotLeakConditionalShadowsIntoNestedFunctions() throws {
    let source = """
    func guardElsePrints(_ callback: ((Int) -> Void)?) {
        guard let print = callback,
              { func inSecondGuardCond() { print(1) }; inSecondGuardCond(); return true }()
        else {
            func nested() { print(2) }
            nested()
            return
        }
        print(3)
    }

    func ifElsePrints(_ callback: ((Int) -> Void)?) {
        if let print = callback,
           { func inSecondIfCond() { print(1) }; inSecondIfCond(); return true }() {
            func insideThen() { print(2) }
            insideThen()
        } else {
            func insideElse() { print(3) }
            insideElse()
        }
    }

    func whileMultiClausePrints(_ next: () -> ((Int) -> Void)?) {
        while let print = next(),
              { func inSecondWhileCond() { print(1) }; inSecondWhileCond(); return true }() {
            func insideWhile() { print(2) }
            insideWhile()
        }
    }

    struct SetterHost {
        var hook: (Int) -> Void {
            get { { _ in } }
            set(print) {
                func inTypeSetter() { print(1) }
                inTypeSetter()
            }
        }

        var print: (Int) -> Void {
            get { { _ in } }
            set {
                _ = newValue
                func inOwnPropertySetter() { print(1) }
                inOwnPropertySetter()
            }
        }
    }

    func localSetterAndBindingOrderHost(_ cb: @escaping (Int) -> Void) {
        let print = cb, chained = { func inSecondBinding() { print(1) }; inSecondBinding(); return 0 }()
        _ = chained
        var hook: (Int) -> Void {
            get { { _ in } }
            set(print) {
                func inLocalSetter() { print(1) }
                inLocalSetter()
            }
        }
        hook = { _ in }
        _ = hook
    }

    func localComputedSelfShadow(_ cb: @escaping (Int) -> Void) {
        var print: (Int) -> Void {
            get { cb }
            set {
                _ = newValue
                func inLocalOwnSetter() { print(1) }
                inLocalOwnSetter()
            }
        }
        print = cb
        _ = print
    }

    func forSequencePrints(_ cb: @escaping (Int) -> Void) {
        for print in ({ func inForSeq() { print(1) }; inForSeq(); return [cb] }()) {
            func inForBody() { print(2) }
            inForBody()
        }
    }

    @propertyWrapper
    struct WrappedAttr {
        var wrappedValue: Int
        init(value: Int) { self.wrappedValue = value }
    }

    func localWrapperAttributePrints() -> Int {
        @WrappedAttr(value: {
            func inWrapperArg() { print(1) }
            inWrapperArg()
            return 1
        }()) var number: Int
        return number
    }

    private struct PrivateLogger {
        func print(_ n: Int) { _ = n }
    }

    extension PrivateLogger {
        func fromExtension() {
            func inExt() { print(2) }
            inExt()
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "design")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/BranchShadows.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map(\.rule) == [
        "DevelopmentCodeFragment",
        "DevelopmentCodeFragment",
        "DevelopmentCodeFragment",
        "DevelopmentCodeFragment",
    ])
    #expect(report.violations.map(\.beginLine) == [5, 18, 78, 92])

    let unshadowedSetterSource = """
    struct UnshadowedSetterHost {
        var hook: (Int) -> Void {
            get { { _ in } }
            set {
                _ = newValue
                func inTypeSetter() { print(1) }
                inTypeSetter()
            }
        }
    }

    func unshadowedLocalSetterHost() {
        var hook: (Int) -> Void {
            get { { _ in } }
            set {
                _ = newValue
                func inLocalSetter() { print(1) }
                inLocalSetter()
            }
        }
        hook = { _ in }
        _ = hook
    }
    """
    let unshadowedReport = Analyzer.analyze(
        sources: [(path: "Sources/Neg/UnshadowedSetters.swift", source: unshadowedSetterSource)],
        rules: loaded.rules
    )
    #expect(unshadowedReport.errors.isEmpty)
    #expect(unshadowedReport.violations.map(\.rule) == ["DevelopmentCodeFragment", "DevelopmentCodeFragment"])
    #expect(unshadowedReport.violations.map(\.beginLine) == [6, 17])
}

@Test func sameTypeTrackingPreservesClosureCapturesIfConfigAndShadowsAcrossAllBranches() throws {
    let source = """
    struct UnrelatedBox {
        let keptWithoutElse = 0
        let allBranchShadowed = 0
    }

    struct CapturedPeer {
        private let hidden = 1
        private let ifConfigField = 2
        private let keptWithoutElse = 3
        private let allBranchShadowed = 4
        private let dead = 5

        func captureExplicit(_ other: CapturedPeer) -> () -> Int {
            return { [other] in other.hidden }
        }

        func conditionalPeer(_ other: CapturedPeer) -> Int {
            #if DEBUG
            let copy = other
            #else
            let copy = self
            #endif
            return copy.ifConfigField
        }

        func partialShadowWithoutElse(_ other: CapturedPeer) -> Int {
            #if DEBUG
            let other = UnrelatedBox()
            #endif
            return other.keptWithoutElse
        }

        func shadowedInEveryBranch(_ other: CapturedPeer) -> Int {
            #if DEBUG
            let other = UnrelatedBox()
            #else
            let other = UnrelatedBox()
            #endif
            return other.allBranchShadowed
        }

        func escapedSelf(_ `self`: UnrelatedBox) -> Int {
            `self`.allBranchShadowed
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/CaptureAndIfConfig.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    let unusedFields = report.violations.filter { $0.rule == "UnusedPrivateField" }
    #expect(unusedFields.map(\.description) == [
        "Avoid unused private fields such as 'allBranchShadowed'.",
        "Avoid unused private fields such as 'dead'.",
    ])
}

@Test func curriedTypeQualifiedCallsRespectInstanceAndStaticOverloadArities() throws {
    let externalSource = """
    struct FileCurriedTarget {
        fileprivate func ping() {}
        fileprivate func ping(_ x: Int) { _ = x }

        fileprivate static func make() -> () -> Void { {} }
        fileprivate static func make(_ x: Int) -> () -> Void { { _ = x } }
    }

    func invokeCurriedExternal(_ t: FileCurriedTarget) {
        FileCurriedTarget.ping(t)()
        FileCurriedTarget.make(1)()
    }
    """

    let intraSource = """
    struct IntraCurriedTarget {
        private func ping() {}
        private func ping(_ x: Int) { _ = x }

        private static func make() -> () -> Void { {} }
        private static func make(_ x: Int) -> () -> Void { { _ = x } }

        func entry(_ other: IntraCurriedTarget) {
            Self.ping(other)()
            Self.make(1)()
        }
    }

    struct InitializerCurriedTarget {
        private static func ping() -> () -> Int { { 0 } }
        private static func ping(_ x: Int) -> () -> Int { { x } }
        static let staticValue = InitializerCurriedTarget.ping(1)()

        private func inst() -> Int { 0 }
        private func inst(_ x: Int) -> Int { x }
        let instValue = Self.inst(InitializerCurriedTarget())()
    }

    struct MixedStaticInstanceOverload {
        private static func ping(_ x: Int) -> () -> Int { { x } }
        private func ping() -> Int { 0 }
        static let result = MixedStaticInstanceOverload.ping(1)()
    }

    struct LiteralCurriedHost: ExpressibleByIntegerLiteral {
        init(integerLiteral value: Int) { _ = value }
        private func ping() {}
        private func ping(_ x: Int) { _ = x }
        static func test() { LiteralCurriedHost.ping(1)() }
    }

    struct StringLiteralMixedHost: ExpressibleByStringLiteral {
        init(stringLiteral value: String) { _ = value }
        private static func ping(_ x: Int) -> () -> Int { { x } }
        private func ping(_ x: Int = 0) -> Int { x }
        static let result = StringLiteralMixedHost.ping(-1)()
    }
    struct QualifiedLiteralCurriedHost: Swift.ExpressibleByIntegerLiteral {
        init(integerLiteral value: Int) { _ = value }
        private static func ping(_ x: Int) -> (Int) -> Int { { $0 + x } }
        private func ping(_ x: Int) -> Int { x }
        private func ping(_ a: Int, _ b: Int) -> Int { a + b }
        static func run() -> Int { QualifiedLiteralCurriedHost.ping(-1)(2) }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Neg/FileCurried.swift", source: externalSource),
            (path: "Sources/Neg/IntraCurried.swift", source: intraSource),
        ],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "FileCurriedTarget.ping@3",
        "FileCurriedTarget.make@5",
        "IntraCurriedTarget.ping@3",
        "IntraCurriedTarget.make@5",
        "InitializerCurriedTarget.ping@15",
        "InitializerCurriedTarget.inst@20",
        "MixedStaticInstanceOverload.ping@26",
        "LiteralCurriedHost.ping@33",
        "StringLiteralMixedHost.ping@40",
        "QualifiedLiteralCurriedHost.ping@47",
    ])
}

@Test func siblingLocalTypesDoNotSuppressEachOthersUnusedPrivateMethods() throws {
    let source = """
    func firstSibling() {
        struct Local {
            private static func ping() {}
            struct Inner {
                func run() { Local.ping() }
            }
        }
        Local.Inner().run()
    }

    func secondSibling() {
        struct Local {
            private static func ping() {}
        }
        _ = Local.self
    }

    func thirdSibling() {
        struct Local {
            fileprivate static func pong() {}
        }
        Local.pong()
    }

    func fourthSibling() {
        struct Local {
            fileprivate static func pong() {}
        }
        _ = Local.self
    }

    func nestedShadowingBlock() {
        struct Local {
            fileprivate static func ping() {}
        }
        do {
            struct Local {
                fileprivate static func ping() {}
            }
            Local.ping()
        }
        _ = Local.self
    }

    func conditionalLocalScope() {
        #if DEBUG
        struct CondLocal {
            fileprivate static func pong() {}
        }
        #else
        struct CondLocal {
            fileprivate static func pong() {}
        }
        #endif
        CondLocal.pong()
    }

    func outerInstanceCalledInsideShadowingBlock() {
        struct Local {
            fileprivate func ping() {}
            fileprivate func shorthandPing() {}
        }
        let outer: Local? = Local()
        do {
            struct Local {
                fileprivate static func ping() {}
            }
            let copy = outer!
            copy.ping()
            if let outer {
                outer.shorthandPing()
            }
            Local.ping()
        }
    }

    func innerInstanceCallsInsideShadowingBlock() {
        struct Local {
            fileprivate func ping() {}
        }
        do {
            struct Local {
                fileprivate func ping() {}
            }
            Local().ping()
        }
        do {
            struct Local {
                fileprivate func ping() {}
            }
            let inner = Local()
            inner.ping()
        }
        _ = Local.self
    }

    struct MethodShadowedLocalHost {
        fileprivate func hostPing() {}
        private static func sping() {}
        private func ifBranchPing() {}

        func run() {
            struct MethodShadowedLocalHost {
                fileprivate func hostPing() {}
                private static func sping() {}
                func trigger() {
                    hostPing()
                    MethodShadowedLocalHost.sping()
                }
            }
            MethodShadowedLocalHost().hostPing()
            MethodShadowedLocalHost().trigger()
            let inner = MethodShadowedLocalHost()
            inner.hostPing()
            let closure: (MethodShadowedLocalHost) -> Void = { (param: MethodShadowedLocalHost) in
                param.hostPing()
            }
            closure(inner)
            func nested(_ param: MethodShadowedLocalHost) {
                param.hostPing()
            }
            nested(inner)
        }

        func conditionalTypeShadow() {
            #if DEBUG
            struct MethodShadowedLocalHost {
                func noop() {}
            }
            MethodShadowedLocalHost().noop()
            #else
            MethodShadowedLocalHost().ifBranchPing()
            #endif
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/SiblingLocalTypes.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "Local.ping@13",
        "Local.pong@27",
        "Local.ping@34",
        "Local.ping@79",
        "MethodShadowedLocalHost.hostPing@98",
        "MethodShadowedLocalHost.sping@99",
    ])
    let makeField = FieldFacts.init
    let makeParam = ParameterFacts.init
    let makeCall = CallFact.init
    let makeUsage = FunctionUsageFacts.init
    let makeFunc = FunctionFacts.init
    let makeRefs = TypeMemberReferences.init
    let makeMembers = TypeMembers.init
    let makeFragment = TypeFragment.init
    let makeType = TypeFacts.init
    let makeFileRefs = FileReferenceFacts.init
    _ = (makeField, makeParam, makeCall, makeFragment)

    let span = SourceSpan(file: "Manual.swift", beginLine: 1, endLine: 3, effectiveLines: 3)
    let key = TypeKey(module: "Manual", qualifiedName: "ManualHost")
    let privateMethod = makeFunc(
        "ping",
        "ManualHost",
        key,
        .method,
        span,
        FunctionSignatureFacts(
            access: .private,
            isStatic: false,
            isOverride: false,
            hasBody: true,
            returnCount: 0,
            parameters: []
        ),
        .empty,
        makeUsage([], [], [], [], [], nil, [], [])
    )
    let filePrivateMethod = makeFunc(
        "pong",
        "ManualHost",
        key,
        .method,
        span,
        FunctionSignatureFacts(
            access: .fileprivate,
            isStatic: false,
            isOverride: false,
            hasBody: true,
            returnCount: 0,
            parameters: []
        ),
        .empty,
        makeUsage([], [], [], [], [], nil, [], [])
    )
    let filePrivateMemberRefMethod = makeFunc(
        "baz",
        "ManualHost",
        key,
        .method,
        span,
        FunctionSignatureFacts(
            access: .fileprivate,
            isStatic: false,
            isOverride: false,
            hasBody: true,
            returnCount: 0,
            parameters: []
        ),
        .empty,
        makeUsage([], [], [], [], [], nil, [], [])
    )
    let manualFile = FileFacts(
        path: "Manual.swift",
        module: "Manual",
        references: makeFileRefs([], [], ["baz"], [], ["ManualHost.ping"])
    )
    let manualMembers = makeMembers(
        [],
        [privateMethod, filePrivateMethod, filePrivateMemberRefMethod],
        [],
        [],
        [],
        [],
        [],
        false,
        makeRefs([], [])
    )
    let manualType = makeType(key, "ManualHost", .structDecl, .internal, span, [span], manualMembers)
    let manualProject = ProjectFacts(
        files: [manualFile],
        types: [manualType],
        allFunctions: [privateMethod, filePrivateMethod, filePrivateMemberRefMethod],
        mutatedGlobalsByModule: [:],
        mutatedStaticMembersByModule: [:],
        protocolMethodsByProtocol: [:],
        referencedMembersByFile: ["Manual.swift": ["pong"]]
    )
    let unusedMethodRule = try #require(loaded.rules.first { $0.descriptor.name == "UnusedPrivateMethod" })
    if case .project(let evaluate) = unusedMethodRule.evaluator {
        #expect(evaluate(manualProject, unusedMethodRule.context).isEmpty)
    } else {
        Issue.record("Expected project evaluator for UnusedPrivateMethod")
    }
}

@Test func escapedSelfAndUnderscoreBindingsAreTrackedWithoutFalseGlobalMutations() throws {
    let source = """
    struct MutableBox { var count = 0 }

    final class EscapedHost {
        static var count = 0
        private let live = 1
        private let `_` = 2

        static func touchEscapedSelf(_ `self`: inout MutableBox) {
            `self`.count = 1
        }

        static func touchUnescapedShadowedSelf(_ `self`: inout MutableBox) {
            self.count = 1
        }

        static func touchIfAndForShadowedSelf(_ other: MutableBox?, _ boxes: [MutableBox]) {
            if var `self` = other {
                self.count = 1
                _ = self
            }
            for var `self` in boxes {
                self.count = 1
                _ = self
            }
        }

        func readShadowedSelf(_ `self`: Int) -> Int {
            return self
        }

        func unreadEscapedParams(_ `self`: Int, _ `_`: Int) -> Int {
            return live
        }

        func unreadEscapedLocals() {
            let `self` = 1
            let `_` = 2
        }

        func weakSelfShorthand() -> () -> Int {
            return { [weak self] in
                guard let self else { return 0 }
                return self.live
            }
        }
    }

    final class CaptureInitializerMutationHost {
        static var count = 0

        static func mutateInCaptureInit(_ box: MutableBox) -> () -> Int {
            return { [`self` = { self.count = 1; return box }()] in
                return self.count
            }
        }
    }

    enum CatchPairError: Error {
        case single(MutableBox)
        case pair(Int, MutableBox)
    }

    struct ForCaseAndSwitchPatternHost {
        static var switchCount = 0
        static var catchCount = 0
        fileprivate static func target() -> Int { 1 }
        private static func next(_ value: inout Int) -> Int {
            value += 1
            return value
        }
        private static func catchNext(_ value: inout Int) -> Int {
            value += 1
            return value
        }
        private static func altNext() -> Int { 1 }

        static func scanPatterns(_ box: MutableBox) {
            for case ForCaseAndSwitchPatternHost.target() in [1, 2, 3] {}
            switch (1, box) {
            case (next(&self.switchCount), let `self`):
                _ = self
            default:
                break
            }
            do {
                throw CatchPairError.pair(1, box)
            } catch CatchPairError.pair(catchNext(&self.catchCount), let `self`) {
                _ = self
            } catch {
                _ = error
            }
            do {
                throw CatchPairError.single(box)
            } catch CatchPairError.single(let altNext), CatchPairError.pair(altNext(), let altNext) {
                _ = altNext
            } catch {
                _ = error
            }
        }
    }

    struct EscapedOptionalShorthandHost {
        private let `_`: Int? = 2
        func read() -> Int {
            guard let `_` else { return 0 }
            return `_`
        }
    }

    struct EscapedUnusedMethodHost {
        private func `_`() {}
    }

    struct EscapedUsedFieldHost {
        private let `_` = 1
        func read() -> Int { `_` }
    }

    struct EscapedUsedMethodHost {
        private func `_`() {}
        func run() { `_`() }
    }
    """

    let loaded = try RulesetLoader.load(spec: "design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/EscapedSelfAndUnderscore.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.filter { $0.rule == "GlobalVariable" }.map(\.description) == [
        "Avoid using the mutable global variable CaptureInitializerMutationHost.count.",
        "Avoid using the mutable global variable ForCaseAndSwitchPatternHost.switchCount.",
        "Avoid using the mutable global variable ForCaseAndSwitchPatternHost.catchCount.",
    ])
    #expect(report.violations.filter { $0.rule != "GlobalVariable" }.map { "\($0.rule)@\($0.beginLine):\($0.description)" } == [
        "UnusedPrivateField@6:Avoid unused private fields such as '_'.",
        "UnusedFormalParameter@31:Avoid unused parameters such as '_'.",
        "UnusedFormalParameter@31:Avoid unused parameters such as 'self'.",
        "UnusedLocalVariable@36:Avoid unused local variables such as 'self'.",
        "UnusedLocalVariable@37:Avoid unused local variables such as '_'.",
        "UnusedPrivateMethod@111:Avoid unused private methods such as '_'.",
    ])
}

@Test func overloadArityChecksTypeQualifiedCallsNestedCallsAndFileprivateCallers() throws {
    let source = """
    struct OverloadDead {
        static let value = OverloadDead.make()
        static func make() -> Int { 1 }
        private static func make(_ n: Int) -> Int { n }

        func loop() -> Int { 1 }
        private func loop(_ n: Int) -> Int { n <= 0 ? 0 : loop(n - 1) }
        func entry() -> Int { loop() }
    }

    struct OverloadCalledFromNested {
        private func loop(_ n: Int) { _ = n }
        func loop() {}
        func run() {
            loop()
            func nested() { loop(1) }
            nested()
        }
    }

    struct FilePrivateOverload {
        func ping() {}
        fileprivate func ping(_ n: Int) { _ = n }
    }
    func callZeroArg(_ s: FilePrivateOverload) { s.ping() }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/OverloadArities.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "OverloadDead.make@4",
        "OverloadDead.loop@7",
        "FilePrivateOverload.ping@23",
    ])
}

@Test func byteOffsetsIsolateSingleLineExternalCallsAndLocalTypes() throws {
    let source = """
    struct SingleLineCaller { fileprivate func ping() {} }; func invokeOnSameLine(_ s: SingleLineCaller) { s.ping() }
    func firstOneLine() { struct Local { private let x = 0 } }; func secondOneLine() { struct Local { let x = 0; func read() -> Int { x } } }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/SingleLineOffsets.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.count == 1)
    #expect(report.violations[0].rule == "UnusedPrivateField")
    #expect(report.violations[0].typeName == "Local")
    #expect(report.violations[0].beginLine == 2)
    #expect(report.violations[0].description == "Avoid unused private fields such as 'x'.")
}

@Test func switchFallthroughHandlesWhereClauseAndIfConfigBranches() throws {
    let source = """
    enum SwitchTok { case a(Int), b(Int) }

    func fallthroughWhereOnly(_ t: SwitchTok) -> Int {
        switch t {
        case .a(let val):
            fallthrough
        case .b(let val) where val > 0:
            return 1
        default:
            return 0
        }
    }

    func fallthroughAcrossIfConfig(_ t: SwitchTok) -> Int {
        switch t {
        case .a(let text):
            fallthrough
        #if DEBUG
        case .b(let text):
            return text
        #else
        case .b(let text):
            return text + 1
        #endif
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/FallthroughEdge.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map(\.description) == [
        "Avoid unused local variables such as 'val'.",
    ])
}

@Test func backtickEscapedTypesExtensionsOptionalsAndParenthesizedLoopCountsWorkConsistently() throws {
    let source = """
    indirect enum `enum` { case leaf(`enum`) }

    struct `struct` {
        private static let secret = 1
        static var flag = false
        private let cb: `Optional`<() -> Void> = nil
        func read() -> Int {
            cb?()
            return `struct`.secret
        }
    }

    extension `struct` {
        static func toggle() {
            flag = true
        }
    }

    func parenNestedCount(_ c: [Int]) -> Int {
        var i = 0
        while (c.count.count)() > i { i += 1 }
        return i
    }
    """

    let loaded = try RulesetLoader.load(spec: "design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/BacktickAndParen.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map(\.rule) == [
        "GlobalVariable",
        "CountInLoopExpression",
        "CountInLoopExpression",
    ])
}

@Test func localTypeShadowingHandlesIfConfigBranchesStoredUnwrapsLoopsAndQualifiedCalls() throws {
    let source = """
    struct IfLocal {
        fileprivate static func usedInElse() {}
        fileprivate static func onlyInDebug() {}
    }

    func exerciseIfConfigShadow() {
        #if DEBUG
        struct IfLocal {
            fileprivate static func onlyInDebug() {}
            fileprivate static func unusedInDebug() {}
        }
        IfLocal.onlyInDebug()
        #else
        IfLocal.usedInElse()
        #endif
    }

    struct PropLocal {
        fileprivate func viaIfLet() {}
        fileprivate func viaGuardLet() {}
        fileprivate func innerOnly() {}
    }

    struct PropHost {
        let outer: PropLocal?

        func run() {
            struct PropLocal {
                fileprivate func innerOnly() {}
            }
            if let outer {
                outer.viaIfLet()
            }
            guard let outer else { return }
            outer.viaGuardLet()
            let inner: PropLocal? = PropLocal()
            if let inner {
                inner.innerOnly()
            }
        }
    }

    struct SeqLocal {
        fileprivate func viaClosure() {}
        fileprivate func viaLoop() {}
        fileprivate func typedInnerOnly() {}
    }

    func exerciseLoopsAndClosures(_ values: [SeqLocal]) {
        struct SeqLocal {
            fileprivate func typedInnerOnly() {}
        }
        values.forEach { item in
            item.viaClosure()
        }
        for item in values {
            item.viaLoop()
        }
        let invoke: (SeqLocal) -> Void = { (inner: SeqLocal) in
            inner.typedInnerOnly()
        }
        invoke(SeqLocal())
    }

    struct OuterContainer {
        struct Inner {
            fileprivate static func qualifiedStatic() {}
            fileprivate static func shadowedStatic() {}
            fileprivate func qualifiedInstance() {}
        }
    }

    func exerciseExplicitQualification() {
        struct Inner {
            fileprivate static func shadowedStatic() {}
        }
        OuterContainer.Inner.qualifiedStatic()
        OuterContainer.Inner().qualifiedInstance()
        Inner.shadowedStatic()
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/ShadowEdgeCases.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "IfLocal.onlyInDebug@3",
        "IfLocal.unusedInDebug@10",
        "PropLocal.innerOnly@21",
        "SeqLocal.typedInnerOnly@46",
        "OuterContainer.Inner.shadowedStatic@68",
    ])
}

@Test func crossFileExtensionShadowingUsesMethodFileRanges() throws {
    let fileA = """
    struct CrossLocal {}

    func unrelatedLocalInFileA() {
        struct CrossLocal {
            fileprivate static func usedInB() {}
        }
        CrossLocal.usedInB()
    }
    """

    let fileB = """
    extension CrossLocal {
        fileprivate static func usedInB() {}
        fileprivate static func shadowedInB() {}
    }

    func callExtensionMethod() {
        CrossLocal.usedInB()
    }

    func shadowInFileB() {
        struct CrossLocal {
            fileprivate static func shadowedInB() {}
        }
        CrossLocal.shadowedInB()
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Neg/CrossLocalA.swift", source: fileA),
            (path: "Sources/Neg/CrossLocalB.swift", source: fileB),
        ],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.file):\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "Sources/Neg/CrossLocalB.swift:CrossLocal.shadowedInB@3",
    ])
}

@Test func unreadParametersPreserveFullMetadataAndEscapedNestedMutationsFireGlobalVariable() throws {
    let source = """
    func metaCheck(_ x: Int = 1, _ ys: String...) {}

    struct Outer {
        struct `Inner` {
            static var flag = 0
        }
    }

    func update() {
        Outer.`Inner`.flag = 1
    }
    """

    let fileFacts = try SourceParser.parse(source: source, path: "Sources/Neg/MetaAndEscaped.swift").get()
    let fn = try #require(fileFacts.freeFunctions.first(where: { $0.name == "metaCheck" }))
    #expect(fn.usage.unreadParameters == fn.signature.parameters)
    #expect(fn.usage.unreadParameters.map(\.typeName) == ["Int", "String"])
    #expect(fn.usage.unreadParameters.map(\.hasDefaultValue) == [true, false])
    #expect(fn.usage.unreadParameters.map(\.isVariadic) == [false, true])

    let loaded = try RulesetLoader.load(spec: "design")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/MetaAndEscaped.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.rule)@\($0.beginLine)" } == [
        "GlobalVariable@5",
    ])
    #expect(report.violations.first?.description.contains("flag") == true)
}

@Test func explicitlyTypedForInAndExplicitOuterQualificationIsolateInnerAndOuterTypes() throws {
    let source = """
    struct ForLocal {
        fileprivate func ping() {}
    }

    func runTypedLoop() {
        struct ForLocal {
            fileprivate func ping() {}
        }
        for item: ForLocal in [ForLocal()] {
            item.ping()
        }
    }

    final class LoopItem {
        private let secret = 1
        private func helper() -> Int { 1 }

        func scan(_ items: [LoopItem]) -> Int {
            var total = 0
            for item: LoopItem in items {
                total += item.secret + item.helper()
            }
            return total
        }
    }

    struct QualContainer {
        struct Inner {
            fileprivate static func ping() {}
            fileprivate func inst() {}
        }
    }

    func runQualifiedIsolation() {
        struct Inner {
            fileprivate static func ping() {}
            fileprivate func inst() {}
        }
        QualContainer.Inner.ping()
        QualContainer.Inner().inst()
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/TypedLoopAndQual.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "ForLocal.ping@2",
        "Inner.ping@36",
        "Inner.inst@37",
    ])
}

@Test func exhaustiveIfConfigDeclarationsAndNestedLocalTypesPropagateShadowsAndExclusions() throws {
    let source = """
    struct Box {
        fileprivate static func ping() {}
    }

    func runExhaustiveType() {
        #if TEST
        struct Box {
            fileprivate static func ping() {}
        }
        #else
        struct Box {
            fileprivate static func ping() {}
        }
        #endif
        Box.ping()
    }

    func runNestedConditional() {
        #if TEST
        struct Outer {
            struct Inner {
                fileprivate static func ping() {}
            }
        }
        #else
        struct Outer {
            struct Inner {
                fileprivate static func ping() {}
            }
        }
        Outer.Inner.ping()
        #endif
    }

    func runExhaustivePrintShadow() {
        #if DEBUG
        let print: (Int) -> Void = { _ in }
        #else
        let print: (Int) -> Void = { _ in }
        #endif
        func inner() {
            print(1)
        }
        inner()
    }
    """

    let loaded = try RulesetLoader.load(spec: "design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/ExhaustiveIfConfig.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.rule):\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "UnusedPrivateMethod:Box.ping@2",
        "UnusedPrivateMethod:Outer.Inner.ping@22",
    ])
}

@Test func storedPropertyShorthandMatchingPatternsConditionalWrappersLabelsAndInitializerNesting() throws {
    let source = """
    @propertyWrapper struct CondBox<T> {
        var wrappedValue: T
        var projectedValue: T { wrappedValue }
    }

    final class Item {
        private let secret = 1
        private func helper() -> Int { 1 }
        var other: Item?

        func show() -> Int {
            guard let other else { return 0 }
            return other.secret + other.helper()
        }
    }

    enum PatToken { case a(Int), b(Int) }

    func extractPatternRead(_ token: PatToken) -> Bool {
        switch token {
        case .a(let text):
            fallthrough
        case .b(let text):
            if case text = 1 { return true }
            return false
        }
    }

    struct WrappedHost {
        #if DEBUG
        @CondBox
        #else
        @CondBox
        #endif
        private var count = 1

        func read() -> Int { $count }
    }

    struct LabeledDead {
        private func loop(x: Int) {
            if x > 0 { loop(x: x - 1) }
        }

        func loop(y: Int) { _ = y }
        func enter() { loop(y: 2) }
    }

    func outerWithLocalInit() {
        struct Local {
            let value = {
                func inner(_ unused: Int) { print(1) }
                inner(2)
                return 1
            }()
        }
        _ = Local()
    }
    """

    let loaded = try RulesetLoader.load(spec: "design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/SpecP2EdgeCases.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.rule):\($0.typeName).\($0.methodName)\($0.functionName)@\($0.beginLine)" } == [
        "UnusedPrivateMethod:LabeledDead.loop@41",
        "DevelopmentCodeFragment:.inner@52",
        "UnusedFormalParameter:.inner@52",
    ])
}

@Test func overloadSignatureMatchingRunsInPolynomialTimeForManyDefaultedParameters() throws {
    let params = (0..<32).map { "_ p\($0): Int = 0" }.joined(separator: ", ")
    let args = (0..<16).map { "\($0)" }.joined(separator: ", ")
    let source = """
    struct HugeDefaults {
        private func run(\(params), tail: Int) {
            _ = tail
        }
        func run(\(params), other: Int) {
            _ = other
        }
        func enter() {
            run(\(args), other: 1)
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode/UnusedPrivateMethod")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/HugeDefaults.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.rule):\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "UnusedPrivateMethod:HugeDefaults.run@2",
    ])
}

@Test func localAndRelativeNestedStaticMutationsIsolateDeclarations() throws {
    let source = """
    func mutateLocalA() {
        struct Local { static var flag = 0 }
        Local.flag = 1
    }

    func keepLocalBImmutable() {
        struct Local { static var flag = 0 }
    }

    struct Host {
        func run() {
            struct Local {
                static var flag = 0
                static func bump() { Self.flag = 1 }
            }
            Local.bump()
        }
    }

    enum Outer {
        enum Middle {
            enum `Inner` { static var flag = 0 }
        }

        static func update() {
            Middle.`Inner`.flag = 1
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "design")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/LocalAndRelativeMutations.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.rule)@\($0.beginLine)" } == [
        "GlobalVariable@2",
        "GlobalVariable@13",
        "GlobalVariable@22",
    ])
}

@Test func inheritanceQualifiedAliasesAndSameTypeAliasesAndExtensionsResolveReceivers() throws {
    let source = """
    class Base {
        fileprivate func ping() {}
    }
    final class Child: Base {}
    func useChild(_ child: Child) { child.ping() }

    struct AliasContainer {
        struct Inner {
            fileprivate static func ping() {}
        }
    }
    typealias ContainerAlias = AliasContainer
    func useQualifiedAlias() {
        struct Inner {
            fileprivate static func ping() {}
        }
        ContainerAlias.Inner.ping()
    }

    typealias PairAlias = AliasPair
    struct AliasPair {
        private let secret = 1
        private func helper() -> Int { 1 }
        static func use(_ lhs: PairAlias) -> Int {
            lhs.secret + lhs.helper()
        }
    }

    final class SplitItem {
        private let secret = 1
        private func helper() -> Int { 1 }
        var other: SplitItem?
    }
    extension SplitItem {
        func show() -> Int {
            guard let other else { return 0 }
            return other.secret + other.helper()
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/InheritanceAliasesExtensions.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "Inner.ping@15",
    ])
}

@Test func nestedNonExhaustiveIfConfigForwardConditionalFunctionsAndExhaustiveFileReceiversWork() throws {
    let source = """
    struct NestedBox {
        fileprivate static func ping() {}
    }

    func runNestedNonExhaustive() {
        #if FEATURE
        #if DEBUG
        struct NestedBox { fileprivate static func ping() {} }
        #else
        struct NestedBox { fileprivate static func ping() {} }
        #endif
        #endif
        NestedBox.ping()
    }

    func forwardConditionalShadow() {
        print(1)
        #if DEBUG
        func print(_ x: Int) { _ = x }
        #else
        func print(_ x: Int) { _ = x }
        #endif
    }

    struct BranchA { fileprivate func ping() {} }
    struct BranchB { fileprivate func ping() {} }

    func useMergedReceiver() {
        #if DEBUG
        let value = BranchA()
        #else
        let value = BranchA()
        #endif
        value.ping()
    }
    """

    let loaded = try RulesetLoader.load(spec: "design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/ConditionalEdgeCases.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.rule):\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "UnusedPrivateMethod:BranchB.ping@26",
    ])
}

@Test func trailingClosuresLabeledMethodReferencesAndStaticVsInstanceOverloadsResolveAccurately() throws {
    let source = """
    struct TrailingClosureOverloads {
        private func f(_ a: () -> Void, _ b: () -> Void) {
            a()
            b()
        }
        func f() {}
        func run() {
            f {} _: {}
        }
    }

    struct LabeledMethodRefs {
        private func loop(x: Int) {
            if x > 0 { loop(x: x - 1) }
        }
        private func loop(y: Int) { _ = y }
        func takeRef() -> (Int) -> Void {
            self.loop(y:)
        }

        private func curried(x: Int) { _ = x }
        func curried() {}
        func invokeCurried() {
            LabeledMethodRefs.curried(x:)(self)(1)
        }
    }

    struct TrailingVsInt {
        private func loop(dead: Int) {
            if dead > 0 { loop(dead: dead - 1) }
        }
        func loop(_ body: () -> Void) { body() }
        func run() { loop {} }
    }

    struct StaticVsInstance {
        private func ping(_ x: Int) {
            if x > 0 { ping(x - 1) }
        }
        static func ping(_ x: Int) { _ = x }
        func use() { StaticVsInstance.ping(1) }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/OverloadDispatchAndClosures.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "LabeledMethodRefs.loop@13",
        "TrailingVsInt.loop@29",
        "StaticVsInstance.ping@37",
    ])
}

@Test func staticMutationsIsolateNestedLocalsCrossFileLocalsQualifiedShadowedLeavesAndNearestOwners() throws {
    let fileA = """
    func nestedLocalMutation() {
        struct Local { static var flag = 0 }
        do {
            struct Local { static var flag = 0 }
            Local.flag = 1
        }
    }

    func untouchedLocalInFileA() {
        struct CrossLocal { static var flag = 0 }
    }

    enum QualOuter {
        enum Inner { static var flag = 0 }
    }

    func mutateQualifiedUnderLeafShadow() {
        struct Inner {}
        QualOuter.Inner.flag = 1
    }

    enum NearestOuter {
        enum Inner { static var flag = 0 }
        enum Middle {
            enum Inner { static var flag = 0 }
            static func update() { Inner.flag = 1 }
        }
    }
    """

    let fileB = """
    struct CrossLocal { static var flag = 0 }
    func mutateCrossLocalInFileB() { CrossLocal.flag = 1 }
    """

    let loaded = try RulesetLoader.load(spec: "design")
    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Neg/StaticMutA.swift", source: fileA),
            (path: "Sources/Neg/StaticMutB.swift", source: fileB),
        ],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.file)@\($0.beginLine):\($0.description)" } == [
        "Sources/Neg/StaticMutA.swift@4:Avoid using the mutable global variable Local.flag.",
        "Sources/Neg/StaticMutA.swift@14:Avoid using the mutable global variable QualOuter.Inner.flag.",
        "Sources/Neg/StaticMutA.swift@25:Avoid using the mutable global variable NearestOuter.Middle.Inner.flag.",
        "Sources/Neg/StaticMutB.swift@1:Avoid using the mutable global variable CrossLocal.flag.",
    ])
}

@Test func nestedTransitiveInheritanceAndPrivateFileInheritanceRespectScope() throws {
    let fileA = """
    enum Scope {
        class Base { fileprivate func ping() {} }
        class Middle: Base {}
        final class Child: Middle {}
    }

    func runNestedChild(_ child: Scope.Child) {
        child.ping()
    }

    private class IsoChild: IsoBase {}
    """

    let fileB = """
    private class IsoChild {
        func ping() {}
    }

    class IsoBase {
        fileprivate func ping() {}
    }

    func runIsolated() {
        IsoChild().ping()
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Neg/InheritA.swift", source: fileA),
            (path: "Sources/Neg/InheritB.swift", source: fileB),
        ],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.file):\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "Sources/Neg/InheritB.swift:IsoBase.ping@6",
    ])
}

@Test func ownerRelativeAliasesShadowedAliasesClosureParamsAndStaleConditionalReceiversResolveCleanly() throws {
    let source = """
    final class OwnerAliasPair {
        typealias Peer = OwnerAliasPair
        var other: Peer?
        private let secret = 1
        private func helper() -> Int { 1 }
    }
    extension OwnerAliasPair {
        func read() -> Int {
            guard let other else { return 0 }
            return other.secret + other.helper()
        }
    }

    typealias OriginalPair = ShadowPair
    struct ShadowPair {
        private let secret = 1
        private func helper() -> Int { 1 }
        func read() -> Int {
            struct ShadowPair {}
            let value = OriginalPair()
            return value.secret + value.helper()
        }
        func makeClosure() -> (OriginalPair) -> Int {
            { (p: OriginalPair) in p.secret + p.helper() }
        }
    }

    struct CondA { fileprivate func ping() {} }
    struct CondB { fileprivate func ping() {} }
    func makeCondB() -> CondB { CondB() }

    func runStaleReplacement(_ value: CondA) {
        _ = value
        do {
            #if DEBUG
            let value = CondB()
            #else
            let value = makeCondB()
            #endif
            value.ping()
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/AliasAndCondReceiver.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    // Both branches replace the parameter with CondB, so CondA.ping is unused.
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)" } == ["CondA.ping"])

    let ambiguous = source + "\nfunc makeCondB(_ n: Int) -> CondA { _ = n; return CondA() }"
    let unresolved = Analyzer.analyze(
        sources: [(path: "Sources/Neg/AliasAndCondReceiver.swift", source: ambiguous)],
        rules: loaded.rules
    )
    #expect(unresolved.errors.isEmpty)
    #expect(unresolved.violations.isEmpty)
}

@Test func additionalTrailingClosuresExactRefsPartialCurriedStaticSelfAndQualifiedClosureAliasesWork() throws {
    let source = """
    struct ExtraTrailing {
        private func f(_ a: () -> Void, then n: Int) {
            if n > 0 { f(a, then: n - 1) }
        }
        func f(_ a: () -> Void, then b: () -> Void) {
            a()
            b()
        }
        func run() { f {} then: {} }
    }

    struct ExactRefDefaults {
        private func loop(x: Int, y: Int = 0) {
            if x > 0 { loop(x: x - 1, y: y) }
        }
        func loop(x: Int) { _ = x }
        func take() -> (Int) -> Void { self.loop(x:) }
    }

    struct PartialCurried {
        private func f(x: Int) { _ = x }
        func f(y: Int) { _ = y }
        func take() -> (Int) -> Void { PartialCurried.f(x:)(self) }
    }

    struct ExplicitCurriedVsStatic {
        private static func ping(_ n: Int) {
            if n > 0 { ping(n - 1) }
        }
        func ping(x: Int) { _ = x }
        func run() { ExplicitCurriedVsStatic.ping(x:)(self)(1) }
    }

    struct StaticSelfDispatch {
        fileprivate func f(_ x: Int) {
            if x > 0 { f(x - 1) }
        }
        static func f(_ x: Int) { _ = x }
        static func run() { self.f(1) }
    }

    struct UnrelatedSelfCaller {
        static func ping() {}
        static func run() { Self.ping() }
    }
    struct OtherFileprivatePing {
        fileprivate static func ping() {}
    }

    enum Callbacks {
        typealias Date = () -> Void
    }
    struct QualifiedClosureAlias {
        private func f(_ body: Callbacks.Date) { body() }
        func f() {}
        func run() { f {} }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/ExactOverloadAndDispatch.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "ExtraTrailing.f@2",
        "ExactRefDefaults.loop@13",
        "ExplicitCurriedVsStatic.ping@27",
        "StaticSelfDispatch.f@35",
        "OtherFileprivatePing.ping@47",
    ])
}

@Test func staticMutationsHandleLowercasePrivateFilesSelfUnderShadowLocalNestedAndMixedManualFacts() throws {
    let fileA = """
    enum cache { static var flag = 0 }
    func bumpLowercase() { cache.flag = 1 }

    private enum IsoCache { static var flag = 0 }
    func bumpIsoA() { IsoCache.flag = 1 }

    struct SelfCache {
        static var count = 0
        static func run() {
            struct SelfCache { static var count = 0 }
            Self.count = 1
        }
    }

    struct LocalOuter {
        struct Inner { static var x = 0 }
    }
    func mutateLocalNested() {
        struct LocalOuter {
            struct Inner { static var x = 0 }
            static func bump() { Inner.x = 1 }
        }
        LocalOuter.bump()
    }
    """

    let fileB = """
    private enum IsoCache { static var flag = 0 }
    """

    let loaded = try RulesetLoader.load(spec: "design")
    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Neg/StatScopeA.swift", source: fileA),
            (path: "Sources/Neg/StatScopeB.swift", source: fileB),
        ],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.file)@\($0.beginLine):\($0.description)" } == [
        "Sources/Neg/StatScopeA.swift@1:Avoid using the mutable global variable cache.flag.",
        "Sources/Neg/StatScopeA.swift@4:Avoid using the mutable global variable IsoCache.flag.",
        "Sources/Neg/StatScopeA.swift@8:Avoid using the mutable global variable SelfCache.count.",
        "Sources/Neg/StatScopeA.swift@20:Avoid using the mutable global variable LocalOuter.Inner.x.",
    ])

    let parsedFacts = try SourceParser.parse(
        source: "struct MixedBox { static var value = 0 }",
        path: "Sources/Mixed/Box.swift"
    ).get()
    let manualFacts = FileFacts(
        path: "Sources/Mixed/Manual.swift",
        module: "Mixed",
        references: FileReferenceFacts(mutatedQualifiedMembers: ["MixedBox.value"])
    )
    let mixedProject = TypeMerger.merge(files: [parsedFacts, manualFacts])
    let globalRule = try RulesetLoader.load(spec: "design/GlobalVariable").rules[0]
    guard case .project(let evaluate) = globalRule.evaluator else {
        Issue.record("Expected project evaluator for GlobalVariable")
        return
    }
    let ruleCtx = RuleContext(
        descriptor: globalRule.descriptor,
        ruleSetName: globalRule.ruleSetName,
        priority: globalRule.priority,
        properties: globalRule.properties
    )
    let mixedViolations = evaluate(mixedProject, ruleCtx)
    #expect(mixedViolations.map(\.description) == [
        "Avoid using the mutable global variable MixedBox.value.",
    ])
}

@Test func scopedInheritanceSelfAliasesLocalAliasesGenericConstructorsAndCallDispatchWork() throws {
    let source = """
    class TopBase {
        fileprivate func ping(_ n: Int) {
            if n > 0 { ping(n - 1) }
        }
    }
    enum NS {
        class TopBase { func ping(_ n: Int) { _ = n } }
        class Child: TopBase {}
    }
    func useNSChild(_ c: NS.Child) { c.ping(1) }

    struct SelfAliasPair {
        typealias Peer = Self
        private let secret = 1
        private func helper() {}
        func read(_ other: Peer) {
            _ = other.secret
            other.helper()
        }
    }

    func localAliasScope() {
        struct LocalPair {
            typealias Peer = LocalPair
            private let secret = 1
            private func helper() -> Int { 2 }
            func read(_ p: Peer) -> Int { p.secret + p.helper() }
        }
        _ = LocalPair()
    }

    struct GenericPair<T> {
        private let secret = 1
        private func helper() -> Int { 1 }
        func run() -> Int {
            let copy = GenericPair<T>()
            return copy.secret + copy.helper()
        }
    }

    struct TwoArgExplicit {
        private func f(n: Int, m: Int) {
            if n > 0 { f(n: n - 1, m: m) }
        }
        static func f(n: Int, m: Int) { _ = (n, m) }
        func go() { TwoArgExplicit.f(n:m:)(1, 2) }
    }

    struct UnlabeledPartialApp {
        private func helper(_ x: Int) { _ = x }
        static func helper() {}
        func take() -> (Int) -> Void { UnlabeledPartialApp.helper(self) }
    }

    struct CurriedStaticClosure {
        private static func f(x: Int) -> (Int) -> Int { { x + $0 } }
        func f(y: Int) { _ = y }
        func run() -> Int { CurriedStaticClosure.f(x:)(1)(2) }
    }

    struct NestedStaticSelf {
        fileprivate func ping(_ n: Int) {
            if n > 0 { ping(n - 1) }
        }
        static func ping(_ n: Int) { _ = n }
        static func run() {
            func nested() { self.ping(2) }
            nested()
        }
    }

    struct InlineClosureArg {
        private func f(_ n: Int) {
            if n > 0 { f(n - 1) }
        }
        func f(_ body: () -> Void) { body() }
        func run() { f({}) }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/ScopedInheritAndDispatch.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "TopBase.ping@2",
        "TwoArgExplicit.f@42",
        "NestedStaticSelf.ping@62",
        "InlineClosureArg.f@73",
    ])
}

@Test func staticMutationOwnershipHandlesShadowedLowercaseInitClosureIfConfigPrivateNestedAndReverseMixedFacts() throws {
    let fileA = """
    enum cache { static var flag = 0 }
    struct Entry { var flag = 0 }
    func update(_ cache: inout Entry) { cache.flag = 1 }

    let initResult: Int = {
        struct InitBox {
            static var n = 0
            static func bump() { Self.n += 1 }
        }
        InitBox.bump()
        return InitBox.n
    }()

    func nestedShadowScope() {
        struct LocalOuter {
            struct Inner { static var x = 0 }
            static func f() {
                struct Inner { static var x = 0 }
                Inner.x = 1
            }
        }
        LocalOuter.f()
    }

    func conditionalLocalBox() {
    #if DEBUG
        struct CondBox { static var n = 0 }
    #else
        struct CondBox { static var n = 0 }
    #endif
        CondBox.n += 1
    }

    private enum PrivateOuter {
        enum Inner { static var n = 0 }
    }
    func bumpPrivateNested() { PrivateOuter.Inner.n += 1 }
    """

    let fileB = """
    private enum PrivateOuter {
        enum Inner { static var n = 0 }
    }
    """

    let loaded = try RulesetLoader.load(spec: "design")
    let report = Analyzer.analyze(
        sources: [
            (path: "Sources/Neg/StaticEdgeA.swift", source: fileA),
            (path: "Sources/Neg/StaticEdgeB.swift", source: fileB),
        ],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.file)@\($0.beginLine):\($0.description)" } == [
        "Sources/Neg/StaticEdgeA.swift@7:Avoid using the mutable global variable InitBox.n.",
        "Sources/Neg/StaticEdgeA.swift@18:Avoid using the mutable global variable Inner.x.",
        "Sources/Neg/StaticEdgeA.swift@27:Avoid using the mutable global variable CondBox.n.",
        "Sources/Neg/StaticEdgeA.swift@29:Avoid using the mutable global variable CondBox.n.",
        "Sources/Neg/StaticEdgeA.swift@35:Avoid using the mutable global variable PrivateOuter.Inner.n.",
    ])

    let manualDecl = FileFacts(
        path: "Sources/Mixed/Decl.swift",
        module: "Mixed",
        globals: [GlobalVarFacts(name: "x", ownerType: "ManualCache", line: 1, isStatic: true)]
    )
    let parsedMut = try SourceParser.parse(
        source: "func set() { ManualCache.x = 1 }",
        path: "Sources/Mixed/Mut.swift"
    ).get()
    let parsedPrivate = try SourceParser.parse(
        source: "private enum SecretCache { static var x = 0 }",
        path: "Sources/Mixed/Secret.swift"
    ).get()
    let manualOtherFileMut = FileFacts(
        path: "Sources/Mixed/OtherManual.swift",
        module: "Mixed",
        references: FileReferenceFacts(mutatedQualifiedMembers: ["SecretCache.x"])
    )
    let mixedProject = TypeMerger.merge(files: [manualDecl, parsedMut, parsedPrivate, manualOtherFileMut])
    let globalRule = try RulesetLoader.load(spec: "design/GlobalVariable").rules[0]
    guard case .project(let evaluate) = globalRule.evaluator else {
        Issue.record("Expected project evaluator for GlobalVariable")
        return
    }
    let ruleCtx = RuleContext(
        descriptor: globalRule.descriptor,
        ruleSetName: globalRule.ruleSetName,
        priority: globalRule.priority,
        properties: globalRule.properties
    )
    #expect(evaluate(mixedProject, ruleCtx).map(\.description) == [
        "Avoid using the mutable global variable ManualCache.x.",
    ])
}

@Test func aliasCollisionSelfEscapeLocalAliasIsolationStaticDispatchSameLabelCurriedShorthandGetterAndVariadicClosuresWork() throws {
    let source = """
    class WrongBase {
        fileprivate func ping(_ n: Int) {
            if n > 0 { ping(n - 1) }
        }
    }
    typealias Base = WrongBase
    enum NS {
        class Base { func ping(_ n: Int) { _ = n } }
        class Child: Base {}
    }
    func callNS(_ c: NS.Child) { c.ping(1) }

    struct SelfOwnerA {
        typealias Peer = Self
        let secret = 1
        func helper() {}
    }
    struct ConsumerB {
        private let secret = 2
        private func helper() {}
        func run(_ a: SelfOwnerA.Peer) {
            _ = a.secret
            a.helper()
        }
    }

    struct TargetA { fileprivate func mark() {} }
    struct TargetB { fileprivate func mark() {} }
    struct AliasBox { typealias Peer = TargetA }
    func localAliasOverride() {
        struct AliasBox { typealias Peer = TargetB }
        _ = AliasBox()
    }
    func useFileAlias(_ p: AliasBox.Peer) { p.mark() }

    struct TypedStaticArg {
        private func ping(_ n: Int) { _ = n }
        static func ping(_ n: Int) { _ = n }
        func run(_ n: Int) { TypedStaticArg.ping(n) }
    }

    struct SameLabelCurriedStatic {
        static func f(x: Int) -> (Int) -> Int { { x + $0 } }
        private func f(x: Int) { _ = x }
        func run() -> Int { SameLabelCurriedStatic.f(x:)(1)(2) }
    }

    struct SameLabelCurriedInstance {
        private static func f(x: Int) -> (Int) -> Int { { x + $0 } }
        func f(x: Int) { _ = x }
        func run() { SameLabelCurriedInstance.f(x:)(self)(1) }
    }

    struct ShorthandStaticGetter {
        fileprivate func ping(_ n: Int) {
            if n > 0 { ping(n - 1) }
        }
        static func ping(_ n: Int) { _ = n }
        static var value: Int {
            func nested() { self.ping(2) }
            nested()
            return 1
        }
    }

    struct VariadicInlineClosures {
        private func f(_ bodies: (() -> Void)...) {
            for body in bodies { body() }
        }
        func f(_ n: Int) { _ = n }
        func run() { f({}, {}) }
    }
    """

    let loaded = try RulesetLoader.load(spec: "unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/DispatchAliasVariadic.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map { "\($0.typeName).\($0.methodName.isEmpty ? $0.description : $0.methodName)@\($0.beginLine)" } == [
        "WrongBase.ping@2",
        "ConsumerB.Avoid unused private fields such as 'secret'.@19",
        "ConsumerB.helper@20",
        "TargetB.mark@28",
        "TypedStaticArg.ping@37",
        "SameLabelCurriedStatic.f@44",
        "SameLabelCurriedInstance.f@49",
        "ShorthandStaticGetter.ping@55",
    ])
}

@Test func nestedShadowsLocalTypeReShadowingPrivateExtensionsRelativeManualFactsAndInheritanceAndDispatchWork() throws {
    let staticA = """
    enum cache { enum entry { static var x = 0 } }
    struct Value { var x = 0 }
    struct Box { var entry = Value() }
    func update(_ cache: inout Box) { cache.entry.x += 1 }

    enum DirectShadow {
        static var n = 0
        static func f(_ n: inout Int) { n += 1 }
    }

    func testLocalTypeReshadow(_ Cache: Int) {
        _ = Cache
        do {
            struct Cache { static var n = 0 }
            Cache.n += 1
        }
    }

    private enum ExtOuter {}
    extension ExtOuter {
        enum Inner { static var n = 0 }
    }
    func bumpExt() { ExtOuter.Inner.n += 1 }
    """

    let staticB = """
    private enum ExtOuter {}
    extension ExtOuter {
        enum Inner { static var n = 0 }
    }
    """

    let designLoaded = try RulesetLoader.load(spec: "design")
    let designReport = Analyzer.analyze(
        sources: [
            (path: "Sources/Neg/StaticScopeExtA.swift", source: staticA),
            (path: "Sources/Neg/StaticScopeExtB.swift", source: staticB),
        ],
        rules: designLoaded.rules
    )
    #expect(designReport.errors.isEmpty)
    #expect(designReport.violations.map { "\($0.file)@\($0.beginLine):\($0.description)" } == [
        "Sources/Neg/StaticScopeExtA.swift@14:Avoid using the mutable global variable Cache.n.",
        "Sources/Neg/StaticScopeExtA.swift@21:Avoid using the mutable global variable ExtOuter.Inner.n.",
    ])

    let manualNestedDecl = FileFacts(
        path: "Sources/Mixed/NestedDecl.swift",
        module: "Mixed",
        globals: [GlobalVarFacts(name: "x", ownerType: "Outer.Inner", line: 1, isStatic: true)]
    )
    let parsedRelativeMut = try SourceParser.parse(
        source: "struct Outer { static func set() { Inner.x = 1 } }",
        path: "Sources/Mixed/NestedMut.swift"
    ).get()
    let nestedMixed = TypeMerger.merge(files: [manualNestedDecl, parsedRelativeMut])
    let globalRule = try RulesetLoader.load(spec: "design/GlobalVariable").rules[0]
    guard case .project(let evaluateGlobal) = globalRule.evaluator else {
        Issue.record("Expected project evaluator for GlobalVariable")
        return
    }
    let globalCtx = RuleContext(
        descriptor: globalRule.descriptor,
        ruleSetName: globalRule.ruleSetName,
        priority: globalRule.priority,
        properties: globalRule.properties
    )
    #expect(evaluateGlobal(nestedMixed, globalCtx).map(\.description) == [
        "Avoid using the mutable global variable Outer.Inner.x.",
    ])

    let unusedSource = """
    class OuterParent { fileprivate func ping() {} }
    class NestedShadowChild: OuterParent {
        class OuterParent { fileprivate func ping() {} }
    }
    func runChild(_ c: NestedShadowChild) { c.ping() }

    class WrongAliasBase { fileprivate func ping() {} }
    typealias ChainBase = WrongAliasBase
    enum ChainNS {
        class ChainBase { fileprivate func ping() {} }
        typealias Parent = ChainBase
        class Child: Parent {}
    }
    func runChain(_ c: ChainNS.Child) { c.ping() }

    struct LocalAliasA { fileprivate func mark() {} }
    struct LocalAliasB { fileprivate func mark() {} }
    struct ConsumerBox { typealias Peer = LocalAliasA }
    func useLocalConsumerAlias() {
        struct ConsumerBox { typealias Peer = LocalAliasB }
        let b: ConsumerBox.Peer = LocalAliasB()
        b.mark()
    }

    struct DefaultLeadingStatic {
        private static func f(flag: Bool = false, _ n: Int) { _ = (flag, n) }
        func f() {}
        func run(_ n: Int) { DefaultLeadingStatic.f(n) }
    }

    struct FactoryPartialApp {
        private func f(_ n: Int) { _ = n }
        static func f(_ n: Int) { _ = n }
        func make() -> FactoryPartialApp { self }
        func run() -> (Int) -> Void { FactoryPartialApp.f(make()) }
    }

    struct InferredLiteralStatic {
        private func ping(_ n: Int) { _ = n }
        static func ping(_ n: Int) { _ = n }
        func run() {
            let n = 1
            InferredLiteralStatic.ping(n)
        }
    }

    struct LocalTypedCurried {
        private func f(x: Int) { _ = x }
        static func f(x: Int) -> (Int) -> Void { { _ in _ = x } }
        func run() {
            let n: Int = 1
            LocalTypedCurried.f(x:)(n)(1)
        }
    }
    """

    let unusedLoaded = try RulesetLoader.load(spec: "unusedcode")
    let unusedReport = Analyzer.analyze(
        sources: [(path: "Sources/Neg/InheritAliasDispatchEdge.swift", source: unusedSource)],
        rules: unusedLoaded.rules
    )
    #expect(unusedReport.errors.isEmpty)
    #expect(unusedReport.violations.map { "\($0.typeName).\($0.methodName)@\($0.beginLine)" } == [
        "NestedShadowChild.OuterParent.ping@3",
        "WrongAliasBase.ping@7",
        "LocalAliasA.mark@16",
        "InferredLiteralStatic.ping@39",
        "LocalTypedCurried.f@48",
    ])
}
