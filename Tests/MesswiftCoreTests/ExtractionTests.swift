import Foundation
import MesswiftCore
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

    #expect(project.protocolMethodNamesByModule["Core"] == ["execute", "reset"])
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

@Test func selfAuditMesswiftCorePassesAllDefaultThresholds() throws {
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

    var parsedFiles: [FileFacts] = []
    for path in swiftFiles {
        let content = try String(contentsOfFile: path, encoding: .utf8)
        if !path.contains("/Extraction/") {
            #expect(!content.contains("import SwiftSyntax"), "Non-extraction file imports SwiftSyntax: \(path)")
            #expect(!content.contains("import SwiftParser"), "Non-extraction file imports SwiftParser: \(path)")
            #expect(!content.contains("import SwiftDiagnostics"), "Non-extraction file imports SwiftDiagnostics: \(path)")
        }
        let facts = try SourceParser.parseFile(at: path).get()
        #expect(facts.globals.isEmpty, "Unexpected mutable global in \(path): \(facts.globals)")
        parsedFiles.append(facts)
    }

    let project = TypeMerger.merge(files: parsedFiles)

    for fn in project.allFunctions {
        let label = "\(fn.ownerType ?? "<free>").\(fn.name) (\(fn.span.file):\(fn.span.beginLine))"
        let ccn = computeCCN(fn.controlFlow)
        let npath = computeNPath(fn.controlFlow)
        let cognitive = computeCognitive(fn.controlFlow, nesting: 0)
        let nesting = computeNesting(fn.controlFlow)

        #expect(ccn < 10, "CCN \(ccn) >= 10 for \(label)")
        #expect(npath < 200, "NPath \(npath) >= 200 for \(label)")
        #expect(cognitive < 20, "Cognitive \(cognitive) >= 20 for \(label)")
        #expect(nesting <= 5, "Nesting \(nesting) > 5 for \(label)")
        #expect(fn.span.effectiveLines < 100, "LOC \(fn.span.effectiveLines) >= 100 for \(label)")
        #expect(fn.signature.parameters.count < 10, "Params \(fn.signature.parameters.count) >= 10 for \(label)")
        #expect(fn.signature.returnCount <= 3, "ReturnCount \(fn.signature.returnCount) > 3 for \(label)")
        #expect(fn.usage.unreadParameters.isEmpty, "Unread params \(fn.usage.unreadParameters) in \(label)")
        #expect(fn.usage.locals.filter { !$0.isRead }.isEmpty, "Unread locals in \(label): \(fn.usage.locals.filter { !$0.isRead })")
        #expect(fn.usage.emptyCatchLines.isEmpty, "Empty catch in \(label)")
        #expect(fn.usage.loopCountHits.isEmpty, "Loop count hit in \(label)")

        let forbiddenCalls = fn.usage.calls.filter { ["exit", "print", "debugPrint", "dump"].contains($0.name) }
        #expect(forbiddenCalls.isEmpty, "Forbidden calls \(forbiddenCalls) in \(label)")
    }

    for type in project.types {
        let label = "\(type.name) (\(type.primarySpan.file))"
        let storedFields = type.fields.filter(\.isStored)
        let publicMethods = type.methods.filter { $0.signature.access.isPublicSurface }
        let publicFields = type.fields.filter { $0.access.isPublicSurface }
        let wmc = type.methods.reduce(0) { $0 + computeCCN($1.controlFlow) }
        let lcom4 = computeLCOM4(type)

        #expect(storedFields.count <= 15, "Fields \(storedFields.count) > 15 for \(label)")
        #expect(type.methods.count <= 25, "Methods \(type.methods.count) > 25 for \(label)")
        #expect(publicMethods.count <= 10, "PublicMethods \(publicMethods.count) > 10 for \(label)")
        #expect(publicFields.count + publicMethods.count < 45, "PublicCount >= 45 for \(label)")
        #expect(wmc < 50, "WMC \(wmc) >= 50 for \(label)")
        #expect(type.coupledTypes.count < 13, "CBO \(type.coupledTypes.count) >= 13 for \(label): \(type.coupledTypes.sorted())")
        #expect(lcom4 <= 1, "LCOM4 \(lcom4) > 1 for \(label)")

        let fileRefs = project.referencedMembersByFile[type.primarySpan.file] ?? []
        let usedFieldNames = type.readMemberNames.union(fileRefs)
        for field in type.fields where field.access.isPrivateSurface && field.isStored {
            #expect(usedFieldNames.contains(field.name), "Unused private field \(field.name) in \(label)")
        }
        let usedMethodNames = type.calledMemberNames.union(fileRefs)
        for method in type.methods where method.signature.access.isPrivateSurface && method.kind == .method {
            #expect(usedMethodNames.contains(method.name), "Unused private method \(method.name) in \(label)")
        }
    }
}

private func computeCCN(_ node: ControlNode) -> Int {
    1 + decisionPoints(node)
}

private func decisionPoints(_ node: ControlNode) -> Int {
    switch node {
    case .sequence(let nodes):
        nodes.reduce(0) { $0 + decisionPoints($1) }
    case .branch(_, let cond, let thenBody, let elseBody):
        1 + cond.logicalOps.count
            + cond.nestedClosures.reduce(0) { $0 + decisionPoints($1) }
            + decisionPoints(thenBody)
            + (elseBody.map(decisionPoints) ?? 0)
    case .loop(_, let cond, let body):
        1 + cond.logicalOps.count
            + cond.nestedClosures.reduce(0) { $0 + decisionPoints($1) }
            + decisionPoints(body)
    case .switchChoice(let subject, let cases):
        subject.logicalOps.count
            + subject.nestedClosures.reduce(0) { $0 + decisionPoints($1) }
            + cases.reduce(0) { acc, c in
                let caseWeight = c.isDefault ? 0 : max(1, c.itemCount)
                return acc + caseWeight + c.condition.logicalOps.count
                    + c.condition.nestedClosures.reduce(0) { $0 + decisionPoints($1) }
                    + decisionPoints(c.body)
            }
    case .doCatch(let body, let catches):
        decisionPoints(body) + catches.reduce(0) { $0 + 1 + decisionPoints($1.body) }
    case .closure(let body):
        decisionPoints(body)
    case .expression(let cond):
        cond.logicalOps.count + cond.nestedClosures.reduce(0) { $0 + decisionPoints($1) }
    case .labeledJump, .directRecursion, .empty:
        0
    }
}

private func computeNPath(_ node: ControlNode) -> Int {
    switch node {
    case .sequence(let nodes):
        nodes.reduce(1) { min(10_000, $0 * max(1, computeNPath($1))) }
    case .branch(_, let cond, let thenBody, let elseBody):
        cond.logicalOps.count + computeNPath(thenBody) + (elseBody.map(computeNPath) ?? 1)
    case .loop(_, let cond, let body):
        cond.logicalOps.count + computeNPath(body) + 1
    case .switchChoice(let subject, let cases):
        subject.logicalOps.count + max(1, cases.reduce(0) { $0 + computeNPath($1.body) + $1.condition.logicalOps.count })
    case .doCatch(let body, let catches):
        computeNPath(body) + catches.reduce(0) { $0 + computeNPath($1.body) }
    case .closure(let body):
        computeNPath(body)
    case .expression(let cond):
        1 + cond.logicalOps.count
    case .labeledJump, .directRecursion, .empty:
        1
    }
}

private func computeCognitive(_ node: ControlNode, nesting: Int) -> Int {
    switch node {
    case .sequence(let nodes):
        return nodes.reduce(0) { $0 + computeCognitive($1, nesting: nesting) }
    case .branch(let kind, let cond, let thenBody, let elseBody):
        let base = kind == .elseIfBranch ? 1 : (1 + nesting)
        let condCost = logicalOpSequences(cond.logicalOps)
            + cond.nestedClosures.reduce(0) { $0 + computeCognitive($1, nesting: nesting + 1) }
        let thenCost = computeCognitive(thenBody, nesting: nesting + 1)
        let elseCost: Int
        if let elseBody {
            if case .branch(kind: .elseIfBranch, _, _, _) = elseBody {
                elseCost = computeCognitive(elseBody, nesting: nesting)
            } else {
                elseCost = 1 + computeCognitive(elseBody, nesting: nesting + 1)
            }
        } else {
            elseCost = 0
        }
        return base + condCost + thenCost + elseCost
    case .loop(_, let cond, let body):
        return 1 + nesting + logicalOpSequences(cond.logicalOps)
            + cond.nestedClosures.reduce(0) { $0 + computeCognitive($1, nesting: nesting + 1) }
            + computeCognitive(body, nesting: nesting + 1)
    case .switchChoice(let subject, let cases):
        return 1 + nesting + logicalOpSequences(subject.logicalOps)
            + cases.reduce(0) { $0 + logicalOpSequences($1.condition.logicalOps) + computeCognitive($1.body, nesting: nesting + 1) }
    case .doCatch(let body, let catches):
        return computeCognitive(body, nesting: nesting)
            + catches.reduce(0) { $0 + 1 + nesting + computeCognitive($1.body, nesting: nesting + 1) }
    case .closure(let body):
        return computeCognitive(body, nesting: nesting + 1)
    case .expression(let cond):
        return logicalOpSequences(cond.logicalOps)
    case .labeledJump, .directRecursion:
        return 1
    case .empty:
        return 0
    }
}

private func logicalOpSequences(_ ops: [LogicalOp]) -> Int {
    var count = 0
    var previous: LogicalOp?
    for op in ops {
        if op != previous {
            count += 1
            previous = op
        }
    }
    return count
}

private func computeNesting(_ node: ControlNode) -> Int {
    switch node {
    case .sequence(let nodes):
        return nodes.map(computeNesting).max() ?? 0
    case .branch(_, let cond, let thenBody, let elseBody):
        let closureDepth = cond.nestedClosures.map { 1 + computeNesting($0) }.max() ?? 0
        let thenDepth = 1 + computeNesting(thenBody)
        let elseDepth: Int
        if let elseBody {
            if case .branch(kind: .elseIfBranch, _, _, _) = elseBody {
                elseDepth = computeNesting(elseBody)
            } else {
                elseDepth = 1 + computeNesting(elseBody)
            }
        } else {
            elseDepth = 0
        }
        return max(closureDepth, thenDepth, elseDepth)
    case .loop(_, let cond, let body):
        return max(cond.nestedClosures.map { 1 + computeNesting($0) }.max() ?? 0, 1 + computeNesting(body))
    case .switchChoice(_, let cases):
        return cases.map { 1 + computeNesting($0.body) }.max() ?? 0
    case .doCatch(let body, let catches):
        return max(computeNesting(body), catches.map { 1 + computeNesting($0.body) }.max() ?? 0)
    case .closure(let body):
        return 1 + computeNesting(body)
    case .expression, .labeledJump, .directRecursion, .empty:
        return 0
    }
}

private func computeLCOM4(_ type: TypeFacts) -> Int {
    let fieldNames = Set(type.fields.filter { $0.isStored && !$0.isStatic }.map(\.name))
    let instanceMethods = type.methods.filter {
        $0.kind == .method && !$0.signature.isStatic && $0.usage.wrappedAccessorField == nil
    }
    if instanceMethods.count <= 1 || fieldNames.isEmpty {
        return 1
    }
    var parent = Array(0..<instanceMethods.count)
    func find(_ x: Int) -> Int {
        var cur = x
        while parent[cur] != cur { cur = parent[cur] }
        return cur
    }
    func union(_ a: Int, _ b: Int) {
        let ra = find(a), rb = find(b)
        if ra != rb { parent[ra] = rb }
    }
    let methodNames = Dictionary(
        grouping: instanceMethods.enumerated(),
        by: { $0.element.name }
    )
    for i in 0..<instanceMethods.count {
        let fieldsI = instanceMethods[i].usage.selfFieldAccesses.intersection(fieldNames)
        for j in (i + 1)..<instanceMethods.count {
            let fieldsJ = instanceMethods[j].usage.selfFieldAccesses.intersection(fieldNames)
            if !fieldsI.isDisjoint(with: fieldsJ) {
                union(i, j)
            }
        }
        for called in instanceMethods[i].usage.selfMethodCalls {
            for (j, _) in methodNames[called] ?? [] {
                union(i, j)
            }
        }
    }
    return Set((0..<instanceMethods.count).map(find)).count
}
