import Foundation
import MesswiftCore
import Testing

private func analyzeDesignSingle(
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

private func analyzeDesignMulti(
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

@Test func ruleCatalogExposesAllEightDesignRulesByNameAndClass() {
    let rules = RuleCatalog.defaultRules(for: "design")
    #expect(rules.count == 8)
    #expect(RuleCatalog.defaultRules(for: "Design Rules").count == 8)

    let expectedNames: Set<String> = [
        "ExitExpression",
        "GotoStatement",
        "CountInLoopExpression",
        "DevelopmentCodeFragment",
        "EmptyCatchBlock",
        "CouplingBetweenObjects",
        "GlobalVariable",
        "LackOfCohesionOfMethods",
    ]
    #expect(Set(rules.map(\.descriptor.name)) == expectedNames)

    let expectedPriorities: [String: Int] = [
        "ExitExpression": 1,
        "GotoStatement": 1,
        "CountInLoopExpression": 2,
        "DevelopmentCodeFragment": 2,
        "EmptyCatchBlock": 2,
        "CouplingBetweenObjects": 2,
        "GlobalVariable": 2,
        "LackOfCohesionOfMethods": 2,
    ]
    for rule in rules {
        #expect(rule.ruleSetName == "Design Rules")
        #expect(rule.priority == expectedPriorities[rule.descriptor.name])
        #expect(RuleCatalog.entry(named: rule.descriptor.name)?.descriptor == rule.descriptor)
        #expect(RuleCatalog.entry(named: rule.descriptor.phpmdClass)?.descriptor == rule.descriptor)
    }
}

@Test func exitExpressionDetectsDirectAndModuleExitCallsAndExemptsTopLevelScripts() throws {
    let source = """
    func dieHard(_ flag: Bool) {
        if flag {
            exit(1)
        }
        abort()
    }

    func darwinExit() {
        Darwin.exit(0)
    }

    func glibcExit() {
        Glibc._exit(2)
    }

    func foundationAbort() {
        Foundation.abort()
    }

    func ucrtExit() {
        UCrt.exit(3)
    }

    struct Runner {
        func stop(_ other: Runner) {
            self.exit()
            other.exit()
        }

        func exit() {}

        func crash() {
            _exit(9)
        }

        init(fail: Bool) {
            if fail {
                exit(4)
            }
        }
    }
    """
    let violations = try analyzeDesignSingle(source, ruleName: "ExitExpression")
    #expect(violations.count == 7)

    let dieHard = try #require(violations.first { $0.functionName == "dieHard" })
    #expect(dieHard.beginLine == 3)
    #expect(dieHard.endLine == 3)
    #expect(dieHard.description == "The function dieHard() contains an exit expression.")

    let crash = try #require(violations.first { $0.methodName == "crash" })
    #expect(crash.typeName == "Runner")
    #expect(crash.description == "The method crash() contains an exit expression.")

    let initViolation = try #require(violations.first { $0.methodName == "init" })
    #expect(initViolation.typeName == "Runner")
    #expect(initViolation.description == "The method init() contains an exit expression.")

    #expect(violations.allSatisfy { $0.methodName != "stop" })

    let topLevelScript = """
    import Foundation
    let code: Int32 = 0
    Foundation.exit(code)
    exit(0)
    """
    #expect(try analyzeDesignSingle(topLevelScript, ruleName: "ExitExpression", path: "Sources/CLI/main.swift").isEmpty)
}

@Test func gotoStatementIsLoadableNoOpCompatibilityRule() throws {
    let byName = try #require(RuleCatalog.configuredRule(named: "GotoStatement"))
    let byClass = try #require(RuleCatalog.configuredRule(named: #"PHPMD\Rule\Design\GotoStatement"#))
    #expect(byName.descriptor == byClass.descriptor)
    #expect(byName.priority == 1)

    let source = """
    func labeled(_ items: [Int]) -> Int {
        outer: for x in items {
            if x == 0 { break outer }
            if x < 0 { continue outer }
        }
        return 0
    }
    """
    let report = Analyzer.analyze(sources: [(path: "Sources/Demo/Labeled.swift", source: source)], rules: [byName])
    #expect(report.errors.isEmpty)
    #expect(report.violations.isEmpty)
}

@Test func countInLoopExpressionFlagsWhileAndRepeatWhileButAllowsForIn() throws {
    let source = """
    func scan(_ items: [Int]) -> Int {
        var total = 0
        for item in items {
            total += item
        }
        var i = 0
        while i < items.count {
            total += items[i]
            i += 1
        }
        repeat {
            i -= 1
        } while count(items) > 0 && i > 0
        let cached = items.count
        while i < cached {
            i += 1
        }
        return total
    }
    """
    let violations = try analyzeDesignSingle(source, ruleName: "CountInLoopExpression")
    #expect(violations.count == 2)

    #expect(violations[0].beginLine == 7)
    #expect(violations[0].description == "Avoid using items.count() function in while loops.")
    #expect(violations[1].beginLine == 13)
    #expect(violations[1].description == "Avoid using count() function in repeat-while loops.")
}

@Test func developmentCodeFragmentDefaultsCustomListAndIgnoreNamespaces() throws {
    let source = """
    func freeDebug(_ x: Int) {
        print(x)
        debugPrint(x)
        dump(x)
        NSLog("val")
        Swift.print(x)
        Foundation.NSLog("val2")
        MyLogger.print(x)
    }

    struct Worker {
        func work(_ x: Int) {
            debugPrint(x)
        }
    }
    """
    let defaultViolations = try analyzeDesignSingle(source, ruleName: "DevelopmentCodeFragment")
    #expect(defaultViolations.count == 7)
    #expect(defaultViolations[0].beginLine == 2)
    #expect(defaultViolations[0].description == "The function freeDebug() calls the typical debug function print() which is mostly only used during development.")
    #expect(defaultViolations.contains { $0.beginLine == 6 && $0.description.contains("print()") })
    #expect(defaultViolations.contains { $0.beginLine == 7 && $0.description.contains("NSLog()") })
    #expect(!defaultViolations.contains { $0.beginLine == 8 })

    let methodViolation = try #require(defaultViolations.first { $0.methodName == "work" })
    #expect(methodViolation.description == "The method Worker::work() calls the typical debug function debugPrint() which is mostly only used during development.")

    let ignoreNSViolations = try analyzeDesignSingle(
        source,
        ruleName: "DevelopmentCodeFragment",
        overrides: ["ignore-namespaces": "true"]
    )
    #expect(ignoreNSViolations.count == 8)
    #expect(ignoreNSViolations.contains { $0.beginLine == 8 })

    let customSource = """
    func customDebug() {
        print("allowed now")
        TRACE("hit")
        Custom.log("hit2")
        Other.log("miss unless ignore-namespaces")
    }
    """
    let customDefault = try analyzeDesignSingle(
        customSource,
        ruleName: "DevelopmentCodeFragment",
        overrides: ["unwanted-functions": "trace, Custom.log"]
    )
    #expect(customDefault.count == 2)
    #expect(customDefault.map(\.beginLine) == [3, 4])

    let customIgnoreNS = try analyzeDesignSingle(
        customSource,
        ruleName: "DevelopmentCodeFragment",
        overrides: ["unwanted-functions": "log", "ignore-namespaces": "true"]
    )
    #expect(customIgnoreNS.count == 2)
    #expect(customIgnoreNS.map(\.beginLine) == [4, 5])
}

@Test func emptyCatchBlockFlagsEmptyAndCommentOnlyCatches() throws {
    let source = """
    func load() {
        do {
            try stepA()
        } catch {}

        do {
            try stepB()
        } catch is MyError {
            // intentionally ignored
        } catch {
            recover(error)
        }
    }
    """
    let violations = try analyzeDesignSingle(source, ruleName: "EmptyCatchBlock")
    #expect(violations.count == 2)
    #expect(violations[0].beginLine == 4)
    #expect(violations[0].description == "Avoid empty catch blocks in load.")
    #expect(violations[1].beginLine == 8)
    #expect(violations[1].description == "Avoid empty catch blocks in load.")
}

@Test func couplingBetweenObjectsBoundariesCustomMaxSkipsProtocolsAndMergesExtensions() throws {
    func makeCoupledStruct(name: String, depCount: Int, startIndex: Int = 0) -> String {
        var lines = ["struct \(name) {"]
        for index in startIndex..<(startIndex + depCount) {
            lines.append("    let f\(index): Dep\(index)")
        }
        lines.append("    let primitive: Int")
        lines.append("    let text: String")
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    #expect(try analyzeDesignSingle(makeCoupledStruct(name: "Twelve", depCount: 12), ruleName: "CouplingBetweenObjects").isEmpty)

    let thirteen = try analyzeDesignSingle(makeCoupledStruct(name: "Thirteen", depCount: 13), ruleName: "CouplingBetweenObjects")
    #expect(thirteen.count == 1)
    #expect(thirteen[0].description == "The class Thirteen has a coupling between objects value of 13. Consider to reduce the number of dependencies under 13.")

    let fourteen = try analyzeDesignSingle(makeCoupledStruct(name: "Fourteen", depCount: 14), ruleName: "CouplingBetweenObjects")
    #expect(fourteen.count == 1)
    #expect(fourteen[0].description == "The class Fourteen has a coupling between objects value of 14. Consider to reduce the number of dependencies under 13.")

    let customAt = try analyzeDesignSingle(
        makeCoupledStruct(name: "Three", depCount: 3),
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "3"]
    )
    #expect(customAt.count == 1)
    #expect(try analyzeDesignSingle(
        makeCoupledStruct(name: "Two", depCount: 2),
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "3"]
    ).isEmpty)

    let proto = """
    protocol WideProtocol {
        func a(_ x: Dep1, _ y: Dep2, _ z: Dep3) -> Dep4
    }
    """
    #expect(try analyzeDesignSingle(proto, ruleName: "CouplingBetweenObjects", overrides: ["maximum": "1"]).isEmpty)

    let partA = makeCoupledStruct(name: "Merged", depCount: 7, startIndex: 0)
    var extLines = ["extension Merged {"]
    for index in 7..<13 {
        extLines.append("    func handle\(index)(_ v: Dep\(index)) {}")
    }
    extLines.append("}")
    let mergedViolations = try analyzeDesignMulti(
        [
            (path: "Sources/Demo/Merged.swift", source: partA),
            (path: "Sources/Demo/Merged+Extra.swift", source: extLines.joined(separator: "\n")),
        ],
        ruleName: "CouplingBetweenObjects"
    )
    #expect(mergedViolations.count == 1)
    #expect(mergedViolations[0].description == "The class Merged has a coupling between objects value of 13. Consider to reduce the number of dependencies under 13.")
}

@Test func globalVariableTracksMutationsAcrossFilesStaticVarsAndReportImmutable() throws {
    let declFile = """
    var readOnlyGlobal = 10
    var sameFileMutated = 0
    var crossFileMutated = 0
    var structMutated = Box(value: 0)
    let topLevelConstant = 42

    struct Config {
        static var untouched = false
        static var viaOwner = false
        static var viaSelf = false
        static var viaBare = false
        static var viaCrossFileExt = false
        static let constant = "1.0"

        static func mutateSelf() {
            Self.viaSelf = true
            viaBare = true
        }
    }

    func mutateLocal() {
        sameFileMutated += 1
        structMutated.value = 5
        Config.viaOwner = true
    }
    """
    let siblingFile = """
    func mutateSibling() {
        crossFileMutated = 99
    }

    extension Config {
        static func mutateFromExt() {
            viaCrossFileExt = true
        }
    }
    """
    let sources = [
        (path: "Sources/App/Globals.swift", source: declFile),
        (path: "Sources/App/Mutator.swift", source: siblingFile),
    ]

    let defaultViolations = try analyzeDesignMulti(sources, ruleName: "GlobalVariable")
    let descriptions = Set(defaultViolations.map(\.description))
    #expect(descriptions == [
        "Avoid using the mutable global variable sameFileMutated.",
        "Avoid using the mutable global variable crossFileMutated.",
        "Avoid using the mutable global variable structMutated.",
        "Avoid using the mutable global variable Config.viaOwner.",
        "Avoid using the mutable global variable Config.viaSelf.",
        "Avoid using the mutable global variable Config.viaBare.",
        "Avoid using the mutable global variable Config.viaCrossFileExt.",
    ])

    let reportImmutableViolations = try analyzeDesignMulti(
        sources,
        ruleName: "GlobalVariable",
        overrides: ["report-immutable": "true"]
    )
    let allDescriptions = Set(reportImmutableViolations.map(\.description))
    #expect(allDescriptions.contains("Avoid using the mutable global variable readOnlyGlobal."))
    #expect(allDescriptions.contains("Avoid using the mutable global variable Config.untouched."))
    #expect(!allDescriptions.contains { $0.contains("topLevelConstant") })
    #expect(!allDescriptions.contains { $0.contains("Config.constant") })
}

@Test func lackOfCohesionOfMethodsDetectsDisjointGroupsExemptsAccessorsStatelessInitAndMergesExtensions() throws {
    let cohesive = """
    struct Cohesive {
        var a: Int
        var b: Int

        mutating func stepOne() { a += 1 }
        mutating func stepTwo() { a += b }
        func readB() -> Int { b + helper() }
        func helper() -> Int { 42 }
        func pureRecursive(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return pureRecursive(n - 1)
        }
    }
    """
    #expect(try analyzeDesignSingle(cohesive, ruleName: "LackOfCohesionOfMethods").isEmpty)

    let disjointWithInit = """
    class Split {
        var left: Int
        var right: Int

        init(left: Int, right: Int) {
            self.left = left
            self.right = right
        }

        func incrementLeft() { left += 1 }
        func doubleLeft() -> Int { left * 2 }

        func incrementRight() { right += 1 }
        func doubleRight() -> Int { right * 2 }

        func pureHelper() -> Int { 123 }
        subscript(_ i: Int) -> Int { i == 0 ? left : right }
        static func utility() -> Int { 7 }
        deinit {}
    }
    """
    let splitViolations = try analyzeDesignSingle(disjointWithInit, ruleName: "LackOfCohesionOfMethods")
    #expect(splitViolations.count == 1)
    #expect(splitViolations[0].description == "The class Split has a lack of cohesion of methods (LCOM4) value of 2. Its methods form 2 groups that share no state; consider splitting it to keep the value at 1.")

    let bridged = """
    class Bridged {
        var left: Int = 0
        var right: Int = 0

        func touchLeft() { left += 1 }
        func touchRight() { right += 1 }
        func syncBoth() {
            touchLeft()
            touchRight()
        }
    }
    """
    #expect(try analyzeDesignSingle(bridged, ruleName: "LackOfCohesionOfMethods").isEmpty)

    #expect(try analyzeDesignSingle(
        disjointWithInit,
        ruleName: "LackOfCohesionOfMethods",
        overrides: ["maximum": "2"]
    ).isEmpty)

    let accessorsAndLinking = """
    class Carrier {
        private var x: Int = 0
        private var y: Int = 0

        func getX() -> Int { return x }
        func setX(_ value: Int) { self.x = value }
        func getY() -> Int { y }
        func setY(_ value: Int) { self.y = value }
    }

    class LinkedViaAccessor {
        private var count: Int = 0

        func getCount() -> Int { count }
        func setCount(_ next: Int) { self.count = next }

        func doubleCount() -> Int { getCount() * 2 }
        func resetCount() { setCount(0) }
    }
    """
    #expect(try analyzeDesignSingle(accessorsAndLinking, ruleName: "LackOfCohesionOfMethods").isEmpty)

    let proto = """
    protocol Service {
        func alpha()
        func beta()
    }
    """
    let protoFacts = try SourceParser.parse(source: proto, path: "Sources/App/Service.swift").get()
    let protoProject = TypeMerger.merge(files: [protoFacts])
    let protoType = try #require(protoProject.types.first)
    #expect(CohesionMetrics.lcom4(of: protoType) == 1)
    #expect(try analyzeDesignSingle(proto, ruleName: "LackOfCohesionOfMethods", overrides: ["maximum": "0"]).isEmpty)

    let extFileA = """
    class CrossFile {
        var alpha: Int = 0
        var beta: Int = 0

        func workAlpha() { alpha += 1 }
    }
    """
    let extFileB = """
    extension CrossFile {
        func workBeta() { beta += 1 }
    }
    """
    let crossFileViolations = try analyzeDesignMulti(
        [
            (path: "Sources/App/CrossFile.swift", source: extFileA),
            (path: "Sources/App/CrossFile+Beta.swift", source: extFileB),
        ],
        ruleName: "LackOfCohesionOfMethods"
    )
    #expect(crossFileViolations.count == 1)
    #expect(crossFileViolations[0].description.contains("LCOM4) value of 2"))
}

@Test func couplingBetweenObjectsCountsInferredInitializersGenericConstraintsAndQualifiedNestedTypes() throws {
    let source = """
    struct Coordinator<T: GenericConstraint> where T.Item == WhereDep {
        private var resolver = InferredResolver()
        let built = FactoryType.make()
        let token = ConfigHolder.defaultToken
        let firstModel: Alpha.Model
        let secondModel: Beta.Model
        let inferredNested = Gamma.Model()
        let builtinNum = Int.max
        let builtinStr = String()
        let genericList: [T] = []
        #if DEBUG
        let debugHook: DebugDependency
        #endif

        func process<U: MethodConstraint>(_ item: U) where U: MethodWhereConstraint {}
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Sources/App/Coordinator.swift").get()
    let coordinator = try #require(facts.typeFragments.first)
    #expect(coordinator.coupledTypes == [
        "GenericConstraint",
        "WhereDep",
        "InferredResolver",
        "FactoryType",
        "ConfigHolder",
        "Alpha.Model",
        "Beta.Model",
        "Gamma.Model",
        "DebugDependency",
        "MethodConstraint",
        "MethodWhereConstraint",
    ])

    let atEleven = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "11"]
    )
    #expect(atEleven.count == 1)
    #expect(atEleven[0].description.contains("value of 11"))

    let underTwelve = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "12"]
    )
    #expect(underTwelve.isEmpty)
}

@Test func developmentCodeFragmentInspectsComputedPropertiesAndIfConfigBlocks() throws {
    let source = """
    struct Inspector {
        private var backing: Int = 0
        var value: Int {
            get {
                print(backing)
                return backing
            }
            set {
                #if DEBUG
                debugPrint(newValue)
                #endif
                backing = newValue
            }
        }
    }
    """
    let violations = try analyzeDesignSingle(source, ruleName: "DevelopmentCodeFragment")
    #expect(violations.count == 2)
    #expect(violations.map(\.beginLine) == [5, 10])
}

@Test func constrainedExtensionExcludesNominalTypeGenericParametersFromCoupling() throws {
    let source = """
    struct Box<T> {}

    extension Box where T == Payload {
        func extract(_ value: T) -> Payload { value }
    }
    """

    let facts = try SourceParser.parse(source: source, path: "Sources/Demo/Box.swift").get()
    let project = TypeMerger.merge(files: [facts])
    let box = try #require(project.types.first { $0.name == "Box" })
    #expect(box.coupledTypes == ["Payload"])

    let atOne = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "1"]
    )
    #expect(atOne.count == 1)
    #expect(atOne[0].description.contains("value of 1."))

    let atTwo = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "2"]
    )
    #expect(atTwo.isEmpty)
}

@Test func nestedTypeConstrainedExtensionExcludesEnclosingGenericParametersFromCoupling() throws {
    let source = """
    struct Outer<T> {
        struct Inner {}
    }

    extension Outer.Inner where T == Payload {
        func extract(_ value: T) -> Payload { value }
    }
    """

    let facts = try SourceParser.parse(source: source, path: "Sources/Demo/Nested.swift").get()
    let project = TypeMerger.merge(files: [facts])
    let inner = try #require(project.types.first { $0.name == "Outer.Inner" })
    #expect(inner.coupledTypes == ["Payload"])

    let atOne = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "1"]
    )
    #expect(atOne.count == 1)
    #expect(atOne[0].typeName == "Outer.Inner")
    #expect(atOne[0].description.contains("value of 1."))

    let atTwo = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "2"]
    )
    #expect(atTwo.isEmpty)
}

@Test func nestedTypeInsideExtensionOfPrivateGenericOuterExcludesOuterGenericParametersFromCoupling() throws {
    let source = """
    private struct Outer<T> {}

    extension Outer {
        struct Inner {}
    }

    extension Outer.Inner where T == Payload {
        func extract(_ value: T) -> Payload { value }
    }
    """

    let facts = try SourceParser.parse(source: source, path: "Sources/Demo/PrivateOuter.swift").get()
    let project = TypeMerger.merge(files: [facts])
    let inner = try #require(project.types.first { $0.name == "Outer.Inner" })
    #expect(inner.coupledTypes == ["Payload"])

    let atOne = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "1"]
    )
    #expect(atOne.count == 1)
    #expect(atOne[0].typeName == "Outer.Inner")
    #expect(atOne[0].description.contains("value of 1."))

    let atTwo = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "2"]
    )
    #expect(atTwo.isEmpty)
}

@Test func crossFilePrivateOuterGenericDoesNotBleedIntoPublicOuterInner() throws {
    let fileA = """
    private struct Outer<Payload> {}
    """
    let fileB = """
    struct Outer<T> {
        struct Inner {}
    }

    extension Outer.Inner where T == Payload {
        func extract(_ value: T) -> Payload { value }
    }
    """

    let sources = [
        (path: "Sources/Demo/A.swift", source: fileA),
        (path: "Sources/Demo/B.swift", source: fileB),
    ]

    let atOne = try analyzeDesignMulti(
        sources,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "1"]
    )
    #expect(atOne.count == 1)
    #expect(atOne[0].typeName == "Outer.Inner")
    #expect(atOne[0].description.contains("value of 1."))

    let atTwo = try analyzeDesignMulti(
        sources,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "2"]
    )
    #expect(atTwo.isEmpty)

    let fileAWithInnerExtension = """
    private struct Outer<Payload> {}

    extension Outer.Inner {
        func helper() {}
    }
    """
    let withCrossFileExt = try analyzeDesignMulti(
        [
            (path: "Sources/Demo/A.swift", source: fileAWithInnerExtension),
            (path: "Sources/Demo/B.swift", source: fileB),
        ],
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "1"]
    )
    #expect(withCrossFileExt.count == 1)
    #expect(withCrossFileExt[0].typeName == "Outer.Inner")
    #expect(withCrossFileExt[0].description.contains("value of 1."))
}

@Test func couplingBetweenObjectsCountsEnumAssociatedValuesAndFiltersBuiltinsGenericsAndSelf() throws {
    let source = """
    indirect enum Payload<T> {
        case single(Dep01)
        case labeled(first: Dep02, second: [Dep03])
        case generic(Result<Dep04, Dep05>)
        case qualified(Alpha.Dep06, Beta.Dep07)
        case tuple((Dep08, Dep09?))
        case more(Dep10, Dep11, Dep12, Dep13, Dep14)
        case duplicate(Dep01, Dep02)
        case builtin(Int, String, Bool, Optional<Int>)
        case genericParam(T)
        case recursive(Payload<T>)
    }

    enum RawOnly: String {
        case first = "a"
        case second = "b"
    }
    """

    let facts = try SourceParser.parse(source: source, path: "Sources/Demo/Payload.swift").get()
    let payload = try #require(facts.typeFragments.first { $0.name == "Payload" })
    #expect(payload.coupledTypes == [
        "Dep01", "Dep02", "Dep03", "Dep04", "Dep05",
        "Alpha.Dep06", "Beta.Dep07", "Dep08", "Dep09",
        "Dep10", "Dep11", "Dep12", "Dep13", "Dep14",
    ])

    let violations = try analyzeDesignSingle(source, ruleName: "CouplingBetweenObjects")
    #expect(violations.count == 1)
    #expect(violations[0].typeName == "Payload")
    #expect(violations[0].description == "The class Payload has a coupling between objects value of 14. Consider to reduce the number of dependencies under 13.")

    let atThirteen = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "14"]
    )
    #expect(atThirteen.count == 1)
    #expect(atThirteen[0].typeName == "Payload")

    let underThreshold = try analyzeDesignSingle(
        source,
        ruleName: "CouplingBetweenObjects",
        overrides: ["maximum": "15"]
    )
    #expect(underThreshold.isEmpty)

    let twelveDeps = """
    enum TwelvePayload {
        case a(D01, D02, D03, D04, D05, D06)
        case b(D07, D08, D09, D10, D11, D12)
    }
    enum ThirteenPayload {
        case a(D01, D02, D03, D04, D05, D06)
        case b(D07, D08, D09, D10, D11, D12, D13)
    }
    """
    let boundaryViolations = try analyzeDesignSingle(twelveDeps, ruleName: "CouplingBetweenObjects")
    #expect(boundaryViolations.count == 1)
    #expect(boundaryViolations[0].typeName == "ThirteenPayload")
    #expect(boundaryViolations[0].description.contains("value of 13."))
}

@Test func developmentCodeFragmentAndExitExpressionRespectShadowingAndSameTypeMethods() throws {
    let source = """
    struct Logger {
        func print(_ message: String) { _ = message }
        func exit(_ code: Int) { _ = code }
        func callOwn() {
            print("own")
            exit(0)
        }
        func callExplicitGlobal() {
            Swift.print("real")
            Darwin.exit(1)
        }
    }

    extension Logger {
        func callOwnFromExtension() {
            print("ext")
            exit(0)
        }
    }

    func shadowedByParams(print: (String) -> Void, exit: (Int) -> Void) {
        print("param")
        exit(0)
    }

    func shadowedByLocals() {
        let print: (String) -> Void = { _ = $0 }
        let exit: (Int) -> Void = { _ = $0 }
        print("local")
        exit(0)
        Swift.print("explicit")
        Darwin.exit(2)
    }

    func shadowedByClosure(_ run: ((String) -> Void, (Int) -> Void) -> Void) {
        run({ print in _ = print }, { _ in })
        let closure: ((String) -> Void, (Int) -> Void) -> Void = { print, exit in
            print("closure")
            exit(0)
        }
        _ = closure
    }

    func shadowedByNestedFunc() {
        func print(_ s: String) { _ = s }
        func exit(_ c: Int) { _ = c }
        print("nested")
        exit(0)
    }
    """

    let debugViolations = try analyzeDesignSingle(source, ruleName: "DevelopmentCodeFragment")
    #expect(debugViolations.map(\.beginLine) == [9, 31])

    let exitViolations = try analyzeDesignSingle(source, ruleName: "ExitExpression")
    #expect(exitViolations.map(\.beginLine) == [10, 32])
}

@Test func callbackReferencesConnectOnlyInstanceMethods() throws {
    func count(_ callback: String, field: String = "") throws -> Int {
        let source = """
        func rec(_ n: Int, h: (Int) -> Void) { h(n) }
        final class Loader {
            \(field)
            var failures = 0
            var attempts = 0
            func load() {
                attempts += 1
                \(callback)
            }
            func onError(_ code: Int) { failures += code }
        }
        """
        return try analyzeDesignSingle(source, ruleName: "LackOfCohesionOfMethods").count
    }
    for ref in ["onError", "self.onError", "onError(_:)", "self.onError(_:)", "{ self.onError($0) }"] {
        #expect(try count("rec(attempts, h: \(ref))") == 0)
    }
    #expect(try count("let onError: (Int) -> Void = { _ in }; rec(attempts, h: onError)") == 1)
    #expect(try count("rec(attempts, h: Loader().onError)") == 1)
    #expect(try count("rec(attempts, h: onError)", field: "static let onError = 1") == 0)
    #expect(try count("attempts += onError", field: "var onError: Int { 1 }") == 1)
}

@Test func globalVariableDistinguishesLocalWritesFromModuleWrites() throws {
    let globals = "var counter = 0; var values = [0]; var point = (x: 0, y: 0)"
    let locals = """
    func bump(_ n: inout Int) { n += 1 }
    func f() {
        var counter = 0
        counter = 5
        counter += 1
        bump(&counter)
        var values = [1]
        values[0] = counter
        var point = (x: 1, y: 2)
        point.x = counter
    }
    """
    let files = [("Sources/M/A.swift", globals), ("Sources/M/B.swift", locals)]
    #expect(try analyzeDesignMulti(files, ruleName: "GlobalVariable").isEmpty)
    let scoped = """
    var counter = 0
    func f(_ value: Int?) {
        if var counter = value { counter += 1 }
        switch value { case .some(var counter): counter += 1; default: break }
    }
    """
    #expect(try analyzeDesignSingle(scoped, ruleName: "GlobalVariable").isEmpty)
    let real = scoped + "\nfunc g() { counter += 1 }"
    #expect(try analyzeDesignSingle(real, ruleName: "GlobalVariable").count == 1)
}

@Test func globalVariableRespectsParameterScopeAndConditionalGlobals() throws {
    let source = """
    #if DEBUG
    var counter = 0
    #endif
    func bump(_ n: inout Int) -> Int { n += 1; return n }
    func f(counter: Int = bump(&counter)) {}
    class Box { var value = 0 }
    var oldValue = Box()
    var box = Box()
    struct S {
        var box = Box() { didSet { oldValue.value += 1 } }
        func change() { [1].forEach { [box] n in box.value += n } }
    }
    """
    let hits = try analyzeDesignSingle(source, ruleName: "GlobalVariable")
    #expect(hits.map(\.beginLine) == [2])
}

@Test func globalVariableKeepsWritesAfterNestedPatternScopes() throws {
    let source = """
    var counter = 0
    func f(_ n: Int?) {
        if var counter = n { counter += 1 }
        switch 1 {
        case { if case .some(let counter) = n { return counter }; return 0 }(): counter += 1
        default: break
        }
    }
    """
    #expect(try analyzeDesignSingle(source, ruleName: "GlobalVariable").count == 1)
}

@Test func globalVariableKeepsFileBindingsDistinctFromTypeReceivers() throws {
    let source = """
    #if DEBUG
    struct Box { var value = 0 }
    var registry = Box()
    func update() { registry.value = 1 }
    #else
    enum registry { static var value = 0 }
    #endif
    """
    let hits = try analyzeDesignSingle(source, ruleName: "GlobalVariable")
    #expect(hits.map(\.beginLine) == [3])
}

@Test func debugAndExitRulesDistinguishCallResultsFromModules() throws {
    let source = """
    func sample() {
        Swift().print()
        Darwin().exit(0)
        logger().child.trace()
        Swift.print(1)
    }
    """
    let rule = "DevelopmentCodeFragment"
    let defaults = try analyzeDesignSingle(source, ruleName: rule)
    #expect(defaults.map(\.beginLine) == [5])
    let qualified = try analyzeDesignSingle(
        source, ruleName: rule, overrides: ["unwanted-functions": "Logger().child.trace"]
    )
    #expect(qualified.map(\.beginLine) == [4])
    let anyPrefix = try analyzeDesignSingle(
        source, ruleName: rule, overrides: ["ignore-namespaces": "true"]
    )
    #expect(anyPrefix.map(\.beginLine) == [2, 5])
    let exits = try analyzeDesignSingle(source, ruleName: "ExitExpression")
    #expect(exits.isEmpty)
}

@Test func qualifiedDebugNamesAllowCanonicalReceiversAndStandardModules() throws {
    let receiver = String(repeating: "🦊", count: 24)
    let source = """
    func sample() {
        Foundation.\(receiver)cafe\u{301}().trace()
        Logger().trace()
        Logger().other().trace()
        Other().trace()
    }
    """
    let violations = try analyzeDesignSingle(
        source, ruleName: "DevelopmentCodeFragment",
        overrides: ["unwanted-functions": "\(receiver)Café().trace,Logger().trace,Log.trace"]
    )
    #expect(violations.map(\.beginLine) == [2, 3])
}

@Test func debugRuleMatchesQualifiedNameWhenJoinerSharesTheDot() throws {
    let name = "\u{200D}trace"
    let source = """
    func sample() {
        make().\(name)()
        other().\(name)()
    }
    """
    for ignoreNamespaces in ["false", "true"] {
        let violations = try analyzeDesignSingle(
            source, ruleName: "DevelopmentCodeFragment",
            overrides: ["unwanted-functions": "make().\(name)", "ignore-namespaces": ignoreNamespaces]
        )
        #expect(violations.map(\.beginLine) == [2])
    }
}
