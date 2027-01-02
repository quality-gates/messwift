import Foundation
@testable import MesswiftCore
import Testing

@Test func malformedSwiftReturnsProcessingError() {
    let broken = """
    struct Broken {
        func oops( {
            let x =
        }
    """
    let result = SourceParser.parse(source: broken, path: "Sources/App/Broken.swift")
    switch result {
    case .success:
        Issue.record("Expected malformed Swift to fail parsing")
    case .failure(let error):
        #expect(error.file == "Sources/App/Broken.swift")
        #expect(!error.message.isEmpty)
        #expect(error.message.contains(":"))
    }
}

@Test func missingFileReturnsProcessingError() {
    let result = SourceParser.parseFile(at: "/nonexistent/path/DoesNotExist.swift")
    switch result {
    case .success:
        Issue.record("Expected missing file to return ProcessingError")
    case .failure(let error):
        #expect(error.file == "/nonexistent/path/DoesNotExist.swift")
        #expect(!error.message.isEmpty)
    }
}

@Test func moduleInferenceFromPaths() {
    #expect(SourceParser.inferModule(from: "Sources/MesswiftCore/Model/Facts.swift") == "MesswiftCore")
    #expect(SourceParser.inferModule(from: "/repo/Tests/MesswiftCoreTests/ExtractionTests.swift") == "MesswiftCoreTests")
    #expect(SourceParser.inferModule(from: "pkg/custom/File.swift") == "custom")
    #expect(SourceParser.inferModule(from: "Standalone.swift") == "default")
}

@Test func effectiveLOCCountsCodeAndIgnoresCommentsAndBlankLines() throws {
    let source = """
    // Top comment

    /* Outer comment
       /* Nested block comment */
       Still inside comment
    */
    /// Doc comment
    func sample() -> String {
        // Inline comment only line

        let text = \"\"\"
        first line

        third line
        \"\"\"
        return text // trailing comment
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Sources/Demo/Sample.swift").get()
    #expect(facts.freeFunctions.count == 1)
    let span = facts.freeFunctions[0].span
    #expect(span.beginLine == 8)
    #expect(span.endLine == 17)
    #expect(span.physicalLines == 10)
    #expect(span.effectiveLines == 8)
}

@Test func mergesCrossFileExtensionsAndIsolatesPrivateTypes() throws {
    let fileA = """
    public struct Widget {
        private var title: String
        var count: Int = 0 {
            didSet { count = max(0, count) }
        }
        var computed: Int { count + 1 }
        public private(set) var tag: String = ""

        public func getTitle() -> String {
            return title
        }
    }

    private struct LocalBox {
        var value: Int
    }

    extension LocalBox {
        func readValue() -> Int { value }
    }
    """
    let fileB = """
    extension Widget: Codable {
        public func render(using renderer: CustomRenderer) -> String {
            renderer.format(self.title)
        }
    }

    private struct LocalBox {
        var other: String
    }
    """
    let factsA = try SourceParser.parse(source: fileA, path: "Sources/UI/Widget.swift").get()
    let factsB = try SourceParser.parse(source: fileB, path: "Sources/UI/Widget+Codable.swift").get()
    let project = TypeMerger.merge(files: [factsA, factsB])

    let widgets = project.types.filter { $0.name == "Widget" }
    #expect(widgets.count == 1)
    let widget = try #require(widgets.first)
    #expect(widget.primarySpan.file == "Sources/UI/Widget.swift")
    #expect(widget.allSpans.count == 2)
    #expect(widget.conformsToSynthesizedProtocol)
    #expect(widget.inheritedTypes.contains("Codable"))
    #expect(widget.coupledTypes == ["CustomRenderer"])
    #expect(widget.methods.map(\.name) == ["getTitle", "render"])
    #expect(widget.readMemberNames.contains("title"))
    #expect(widget.readMemberNames.contains("count"))

    let storedNames = Set(widget.fields.filter(\.isStored).map(\.name))
    #expect(storedNames == ["title", "count", "tag"])
    let computedField = try #require(widget.fields.first { $0.name == "computed" })
    #expect(!computedField.isStored)
    let tagField = try #require(widget.fields.first { $0.name == "tag" })
    #expect(tagField.access == .public)

    let localBoxes = project.types.filter { $0.name == "LocalBox" }
    #expect(localBoxes.count == 2)
    let boxA = try #require(localBoxes.first { $0.key.privateFile == "Sources/UI/Widget.swift" })
    #expect(boxA.allSpans.count == 2)
    #expect(boxA.methods.map(\.name) == ["readValue"])
}

@Test func tracksLocalShadowingClosureCapturesAndWriteOnlyVsReads() throws {
    let source = #"""
    func exercise(usedParam: Int, unusedParam: Int, _ wildcardParam: Int, inoutParam: inout Int) -> Int {
        var writeOnly = 0
        writeOnly = 5

        var compound = 1
        compound += 2

        var passedInOut = 3
        mutate(&passedInOut)

        var indexed = [1, 2]
        indexed[0] = 9

        let callable = { 10 }
        let interpolated = 4
        let shadowedOuter = 100
        if true {
            let shadowedOuter = 200
            _ = shadowedOuter
        }

        let capturedByClosure = 42
        let closureShadowed = 99
        let fn = { (closureShadowed: Int) in
            return capturedByClosure + closureShadowed
        }

        var optionalVal: Int? = usedParam
        if let optionalVal {
            _ = optionalVal
        }

        guard let guarded = optionalVal else {
            return 0
        }

        for item in indexed {
            _ = item
        }

        inoutParam = 7
        return compound + callable() + fn(1) + guarded + "\(interpolated)".count
    }
    """#
    let facts = try SourceParser.parse(source: source, path: "Sources/App/Usage.swift").get()
    let fn = try #require(facts.freeFunctions.first)

    let unreadParamNames = Set(fn.usage.unreadParameters.map(\.name))
    #expect(unreadParamNames.contains("unusedParam"))
    #expect(!unreadParamNames.contains("usedParam"))
    #expect(!unreadParamNames.contains("_"))
    #expect(fn.signature.parameters.first { $0.name == "inoutParam" }?.isInOut == true)

    let localsByName = Dictionary(grouping: fn.usage.locals, by: \.name)
    #expect(localsByName["writeOnly"]?.first?.isRead == false)
    #expect(localsByName["compound"]?.first?.isRead == true)
    #expect(localsByName["passedInOut"]?.first?.isRead == true)
    #expect(localsByName["indexed"]?.first?.isRead == true)
    #expect(localsByName["callable"]?.first?.isRead == true)
    #expect(localsByName["interpolated"]?.first?.isRead == true)
    #expect(localsByName["capturedByClosure"]?.first?.isRead == true)
    #expect(localsByName["closureShadowed"]?.first?.isRead == false)
    #expect(localsByName["guarded"]?.first?.isRead == true)
    #expect(localsByName["item"]?.first?.isLoopVariable == true)
    #expect(localsByName["item"]?.first?.isRead == true)

    let shadowedEntries = try #require(localsByName["shadowedOuter"])
    #expect(shadowedEntries.count == 2)
    #expect(shadowedEntries[0].isRead == false)
    #expect(shadowedEntries[1].isRead == true)

    let optEntries = try #require(localsByName["optionalVal"])
    #expect(optEntries.count == 2)
    #expect(optEntries[0].isRead == true)
    #expect(optEntries[1].isRead == true)
}

@Test func detectsTrivialAccessorsAndSelfMemberUsage() throws {
    let source = """
    struct Counter {
        private var value: Int = 0
        private var label: String = ""

        func getValue() -> Int {
            return value
        }

        func getLabel() -> String {
            self.label
        }

        mutating func setValue(_ next: Int) {
            self.value = next
        }

        mutating func increment() {
            value += 1
            notify()
        }

        private func notify() {}
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Sources/App/Counter.swift").get()
    let counter = try #require(facts.typeFragments.first)
    let methods = Dictionary(uniqueKeysWithValues: counter.methods.map { ($0.name, $0) })

    #expect(methods["getValue"]?.usage.wrappedAccessorField == "value")
    #expect(methods["getLabel"]?.usage.wrappedAccessorField == "label")
    #expect(methods["setValue"]?.usage.wrappedAccessorField == "value")
    #expect(methods["increment"]?.usage.wrappedAccessorField == nil)
    #expect(methods["increment"]?.usage.selfFieldAccesses.contains("value") == true)
    #expect(methods["increment"]?.usage.selfMethodCalls.contains("notify") == true)
}

@Test func lowersAllControlFlowConstructs() throws {
    let source = """
    func complex(_ n: Int, items: [Int]) throws -> Int {
        guard n > 0 else { return 0 }

        var total = n > 10 ? 10 : n
        if n > 1 && n < 5 || n == 9 {
            total += 1
        } else if n == 6 {
            total += 2
        } else {
            total += 3
        }

        outer: for x in items where x > 0 {
            if x == 99 {
                break outer
            }
            total += x
        }

        var idx = 0
        while idx < items.count {
            idx += 1
        }

        repeat {
            idx -= 1
        } while idx > count(items)

        switch n {
        case 1, 2 where total > 0:
            total += 10
        default:
            total += 20
        }

        do {
            try risky()
        } catch is MyError {
            // intentionally ignored
        } catch {
            total = -1
        }

        if n > 1 {
            return try complex(n - 1, items: items)
        }
        return total
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Sources/App/Flow.swift").get()
    let fn = try #require(facts.freeFunctions.first)

    guard case .sequence(let nodes) = fn.controlFlow else {
        Issue.record("Expected sequence ControlNode")
        return
    }

    let hasGuard = nodes.contains {
        if case .branch(kind: .guardBranch, _, _, _) = $0 { return true }
        return false
    }
    let hasTernary = nodes.contains {
        if case .branch(kind: .ternary, _, _, _) = $0 { return true }
        return false
    }
    let hasIfElseIf = nodes.contains {
        if case .branch(kind: .ifBranch, let cond, _, .some(.branch(kind: .elseIfBranch, _, _, .some))) = $0 {
            return cond.logicalOps == [.and, .or]
        }
        return false
    }
    let hasLabeledJumpInFor = nodes.contains {
        if case .loop(kind: .forIn, _, .branch(kind: .ifBranch, _, .labeledJump, nil)) = $0 {
            return true
        }
        return false
    }
    let hasSwitch = nodes.contains {
        if case .switchChoice(_, let cases) = $0 {
            return cases.count == 2
                && !cases[0].isDefault
                && cases[0].itemCount == 2
                && cases[0].condition.logicalOps == [.and]
                && cases[1].isDefault
        }
        return false
    }
    let hasDoCatchWithEmpty = nodes.contains {
        if case .doCatch(_, let catches) = $0 {
            return catches.count == 2 && catches[0].isEmpty && !catches[1].isEmpty
        }
        return false
    }
    let hasDirectRecursion = nodes.contains {
        if case .branch(kind: .ifBranch, _, .directRecursion, _) = $0 { return true }
        return false
    }

    #expect(hasGuard)
    #expect(hasTernary)
    #expect(hasIfElseIf)
    #expect(hasLabeledJumpInFor)
    #expect(hasSwitch)
    #expect(hasDoCatchWithEmpty)
    #expect(hasDirectRecursion)
    #expect(fn.usage.emptyCatchLines.count == 1)
    #expect(fn.usage.loopCountHits.count == 2)
    #expect(fn.usage.loopCountHits[0].loopKind == "while")
    #expect(fn.usage.loopCountHits[0].name == "items.count")
    #expect(fn.usage.loopCountHits[1].loopKind == "repeat-while")
    #expect(fn.usage.loopCountHits[1].name == "count")
}

@Test func couplingScannerFiltersBuiltinsGenericParamsAndSelf() throws {
    let source = """
    struct Repository<Item: Sendable>: Equatable, Hashable, CustomStorage {
        let id: Int
        let name: String
        let items: [Item]
        let cache: Dictionary<String, CacheEntry>
        let lookup: (QuerySpec) -> Result<Optional<PageToken>, DomainError>

        func fetch<Key: Hashable>(for key: Key, from client: NetworkClient) -> Repository {
            self
        }
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Sources/Data/Repository.swift").get()
    let repo = try #require(facts.typeFragments.first)
    #expect(repo.coupledTypes == ["CustomStorage", "CacheEntry", "QuerySpec", "PageToken", "DomainError", "NetworkClient"])
    #expect(repo.conformsToSynthesizedProtocol)
}

@Test func tracksGlobalsAndFileWideMutations() throws {
    let source = """
    var globalCounter = 0
    let globalConstant = 1

    struct Config {
        static var debugMode = false
        static let version = "1.0"
    }

    func mutateAll() {
        globalCounter += 1
        Config.debugMode = true
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Sources/Core/Globals.swift").get()
    #expect(facts.globals.count == 2)
    #expect(facts.globals[0].name == "globalCounter")
    #expect(!facts.globals[0].isStatic)
    #expect(facts.globals[1].name == "debugMode")
    #expect(facts.globals[1].isStatic)
    #expect(facts.globals[1].ownerType == "Config")

    let project = TypeMerger.merge(files: [facts])
    #expect(project.mutatedGlobalsByModule["Core"]?.contains("globalCounter") == true)
    #expect(project.mutatedStaticMembersByModule["Core"]?.contains("Config.debugMode") == true)
}

@Test func extractsReturnCountsKeyPathsNestedTypesAndProtocolMethods() throws {
    let source = """
    protocol Runnable {
        func execute() -> (Int, String)
        func reset() -> Void
    }

    struct Outer {
        struct Inner {
            let value: Int
        }

        func pair() -> (Int, String) { (1, "a") }
        func nothing() {}
        func selfRecurse(_ n: Int) -> Int {
            if n <= 0 { return 0 }
            return self.selfRecurse(n - 1)
        }
        func keyPathRef() -> KeyPath<Inner, Int> {
            \\Inner.value
        }
        func conditionClosure(_ items: [Int]) -> Bool {
            if items.contains(where: { $0 > 0 }) && !items.isEmpty {
                return true
            }
            return false
        }
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Sources/Core/Extras.swift").get()
    let project = TypeMerger.merge(files: [facts])

    #expect(project.protocolMethodsByProtocol[ProtocolKey(module: "Core", name: "Runnable")] == ["execute", "reset"])
    #expect(project.referencedMembersByFile["Sources/Core/Extras.swift"]?.contains("value") == true)

    let inner = try #require(project.types.first { $0.key.qualifiedName == "Outer.Inner" })
    #expect(inner.fields.map(\.name) == ["value"])

    let outer = try #require(project.types.first { $0.key.qualifiedName == "Outer" })
    let byName = Dictionary(uniqueKeysWithValues: outer.methods.map { ($0.name, $0) })
    #expect(byName["pair"]?.signature.returnCount == 2)
    #expect(byName["nothing"]?.signature.returnCount == 0)

    if case .sequence(let nodes) = byName["selfRecurse"]?.controlFlow {
        #expect(nodes.contains(.directRecursion))
    } else {
        Issue.record("Expected sequence containing directRecursion")
    }

    if case .branch(kind: .ifBranch, let cond, _, _) = byName["conditionClosure"]?.controlFlow {
        #expect(cond.logicalOps == [.and])
        #expect(cond.nestedClosures.count == 1)
    } else {
        Issue.record("Expected ifBranch with nested closure in condition")
    }
}

@Test func nonExtractionFilesDoNotImportSwiftSyntax() throws {
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let coreDir = packageRoot.appendingPathComponent("Sources/MesswiftCore")
    let enumerator = try #require(FileManager.default.enumerator(at: coreDir, includingPropertiesForKeys: nil))

    var swiftFiles: [String] = []
    for case let url as URL in enumerator where url.pathExtension == "swift" {
        swiftFiles.append(url.path)
    }
    swiftFiles.sort()
    #expect(swiftFiles.count >= 12)

    for path in swiftFiles where !path.contains("/Extraction/") {
        let content = try String(contentsOfFile: path, encoding: .utf8)
        #expect(!content.contains("import SwiftSyntax"), "Non-extraction file imports SwiftSyntax: \(path)")
        #expect(!content.contains("import SwiftParser"), "Non-extraction file imports SwiftParser: \(path)")
        #expect(!content.contains("import SwiftDiagnostics"), "Non-extraction file imports SwiftDiagnostics: \(path)")
    }
}

@Test func chainedCallsPreserveQualifiedNamesAndSourcePositions() throws {
    let source = """
    func build() {
        // Début
        café() /* note */
            .`repeat`()
            .item.`class`()
        (Factory<Thing>.make()).run()
    }
    """
    let facts = try SourceParser.parse(source: source, path: "Build.swift").get()
    let calls = try #require(facts.freeFunctions.first).usage.calls
    let expected = [
        CallFact(name: "class", qualifiedName: "café() /* note */\n        .`repeat`().item.class", line: 3, isSelfCall: false),
        CallFact(name: "repeat", qualifiedName: "café().repeat", line: 3, isSelfCall: false),
        CallFact(name: "café", qualifiedName: "café", line: 3, isSelfCall: false),
        CallFact(name: "run", qualifiedName: "Factory<Thing>.make().run", line: 6, isSelfCall: false),
        CallFact(name: "make", qualifiedName: "Factory.make", line: 6, isSelfCall: false),
    ]
    #expect(calls.map(\.qualifiedName) == expected.map(\.qualifiedName))
    #expect(calls == expected)
    #expect(Set(calls) == Set(expected))
}

@Test func nestedOwnersAndAliasesStillResolveThroughMemberPaths() throws {
    let source = """
    struct Outer {
        typealias Alias = Inner
        struct Inner {
            static func check() {
                Outer.Inner.direct()
                Outer.Alias.throughAlias()
                Other.Alias.unrelated()
                make().Inner.notAType()
            }
        }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Nested.swift").get()
    let nested = try #require(file.typeFragments.first { $0.key.qualifiedName == "Outer.Inner" })
    let method = try #require(nested.methods.first)
    #expect(method.usage.memberReferences.calledMemberNames == ["direct", "throughAlias", "make"])
}

@Test func effectiveLinesAndCallsUsePhysicalLinesAcrossTrivia() throws {
    let lines = [
        "func run() {",
        "",
        "    /* a",
        "       b */ start()",
        "        .end()",
        "}",
    ]
    for newline in ["\n", "\r\n", "\r"] {
        let source = lines.joined(separator: newline)
        let facts = try SourceParser.parse(source: source, path: "Lines.swift").get()
        let function = try #require(facts.freeFunctions.first)
        #expect(function.span.effectiveLines == 4)
        #expect(function.usage.calls.map(\.line) == [4, 4])
        #expect(function.usage.calls.map(\.qualifiedName) == ["start().end", "start"])
    }
}

@Test func nestedReceiversKeepTheirOwnNamesAndTypeQualifications() throws {
    let source = """
    func inspect(_ box: Box) {
        make(input().value()).end().read()
        Outer.Inner.build()
        box.Outer.Inner.build()
        (Outer.Inner).field
    }
    """
    let file = try SourceParser.parse(source: source, path: "Read.swift").get()
    let calls = try #require(file.freeFunctions.first).usage.calls
    #expect(calls.map(\.qualifiedName) == [
        "make(input().value()).end().read", "make(input().value()).end", "make",
        "input().value", "input", "Outer.Inner.build", "box.Outer.Inner.build",
    ])
    #expect(file.typeQualifiedCalls == ["Outer.Inner.build"])
    #expect(file.referencedPropertyNames == ["Inner", "field", "Outer"])
}

@Test func memberAliasCollisionsRespectPrefixRewritesAndLocalScope() throws {
    let source = """
    func outer() {
        struct Link {
            typealias next = Link
            static func inspect(_ b: Box) {
                Link.next.next.next.next.next.next.next.next.hit()
                Link.next.next.next.next.next.next.next.next.next.miss()
                b.next.next.next.next.next.next.next.next.unrelated()
                make().next.next.next.next.next.next.next.next.unrelated()
            }
        }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Link.swift").get()
    let link = try #require(file.typeFragments.first { $0.key.qualifiedName == "Link" })
    let method = try #require(link.methods.first)
    #expect(method.usage.memberReferences.calledMemberNames == ["hit", "make"])
    #expect(method.usage.memberReferences.readMemberNames.contains("next"))
    #expect(method.usage.unreadParameters.isEmpty)
}

@Test func sharedTypeQualificationsKeepEachSiteAndResolveSelf() throws {
    let source = """
    struct Outer {
        struct Inner {
            static func inspect() {
                Self.Next.Next.leaf()
                (Outer.Inner.Next).Next.leaf()
            }
        }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Outer.swift").get()
    let steps = try #require(file.referencedMemberSites["Next"])
    #expect(steps.compactMap(\.typeQualification).sorted() == [
        "Outer.Inner", "Outer.Inner", "Outer.Inner.Next", "Outer.Inner.Next",
    ])
    let sites = try #require(file.referencedMemberSites["leaf"])
    #expect(sites.count == 2)
    #expect(sites.allSatisfy { $0.typeQualification == "Outer.Inner.Next.Next" })
    #expect(file.typeQualifiedCalls == ["Outer.Inner.Next.Next.leaf"])
}

@Test func expressionSpelledExtensionsAndWrappedTypePathsKeepTheirReferences() throws {
    let source = """
    extension [Int] {
        private static func hit() {}
        static func check() {
            [Int].hit()
            (((Root.Next<Int>).Next).Next).leaf()
        }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Array.swift").get()
    let method = try #require(file.typeFragments.first?.methods.first { $0.name == "check" })
    #expect(method.usage.memberReferences.calledMemberNames == ["hit"])
    let steps = try #require(file.referencedMemberSites["Next"])
    #expect(steps.compactMap(\.typeQualification).sorted() == ["Root", "Root.Next", "Root.Next.Next"])
    #expect(file.typeQualifiedCalls == ["Root.Next.Next.Next.leaf"])
}

@Test func topLevelAliasesCanShortenOptionalExtensionReceivers() throws {
    let source = """
    typealias LongNamespaceAliasForTheOuterType = X
    extension X.Y? {
        private static func hit() {}
        static func check() { LongNamespaceAliasForTheOuterType.Y?.hit() }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Optional.swift").get()
    let method = try #require(file.typeFragments.first?.methods.first { $0.name == "check" })
    #expect(method.usage.memberReferences.calledMemberNames == ["hit"])
}

@Test func storedPropertyInitializersDistinguishOwnerAliasesFromCallResults() throws {
    let source = """
    struct Names { typealias Alias = Holder }
    struct Holder {
        let peer = Names.Alias()
        let other = String().lowercased().lowercased().lowercased()
        func inspect() {
            peer.consume()
            other.unrelated()
        }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Holder.swift").get()
    let holder = try #require(file.typeFragments.first { $0.key.qualifiedName == "Holder" })
    let method = try #require(holder.methods.first)
    #expect(method.usage.memberReferences.calledMemberNames.contains("consume"))
    #expect(!method.usage.memberReferences.calledMemberNames.contains("unrelated"))
}

@Test func initializerCouplingKeepsOnlyTheNominalPrefixAndCallArguments() throws {
    let source = """
    struct Holder<T> {
        let first = Library.Widget.Factory.shared.Next.Next
        let second = Builder(Input()).Next.Next.Next()
        let third = instance.Next.Next
        let fourth = T.Item.shared.Other
        let fifth = Swift.String.self
        let sixth = Registry.shared.Next
    }
    """
    let file = try SourceParser.parse(source: source, path: "Holder.swift").get()
    let holder = try #require(file.typeFragments.first)
    #expect(holder.coupledTypes == ["Library.Widget.Factory", "Builder", "Input", "Registry"])
}
