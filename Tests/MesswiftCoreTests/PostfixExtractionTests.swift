import Foundation
@testable import MesswiftCore
import Testing

@Test func methodResultsKeepOffsetsAndVisitEachArgumentOnce() throws {
    let source = """
    func build(_ box: Box) {
        box.start(seed()).grow() /* note */
            .`repeat`(size: count())
            .finish { first() } then: { last() }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Chain.swift").get()
    let function = try #require(file.freeFunctions.first)
    let calls = function.usage.calls
    #expect(calls.map(\.name) == ["finish", "repeat", "grow", "start", "seed", "count", "first", "last"])
    #expect(calls.map(\.argumentCount) == [2, 1, 0, 1, 0, 0, 0, 0])
    #expect(calls.map(\.line) == [2, 2, 2, 2, 2, 3, 4, 4])
    #expect(calls[0].qualifiedName == "box.start(seed()).grow() /* note */\n        .`repeat`(size: count()).finish")
    #expect(calls[1].qualifiedName == "box.start(seed()).grow().repeat")
    #expect(function.usage.unreadParameters.isEmpty)
    #expect(function.controlFlow == .sequence([.closure(.empty), .closure(.empty)]))
    let site = try #require(file.referencedMemberSites["repeat"]?.first)
    let escaped = try #require(source.range(of: "`repeat`"))
    #expect(site.offset == source[..<escaped.lowerBound].utf8.count)
    #expect(site.callSignature == CallSignature(labels: [.named("size")], dispatch: .instance))
    let finish = try #require(file.referencedMemberSites["finish"]?.first)
    #expect(finish.callSignature?.labels == [.trailingClosure, .named("then", requiresClosure: true)])
    #expect(file.referencedPropertyNames.isEmpty)
}

@Test func postfixChainsKeepRecursionAndNestedScopesInOperands() throws {
    let source = """
    func visit(_ input: Node) {
        visit(input).a().b().c(visit(input)).d {
            struct Local { func inside() { log() } }
            func use() { Local().inside() }
            use()
        }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Visit.swift").get()
    let visit = try #require(file.freeFunctions.first { $0.name == "visit" })
    #expect(visit.controlFlow == .sequence([.sequence([.directRecursion, .directRecursion]), .closure(.empty)]))
    #expect(visit.usage.calls.map(\.name) == ["d", "c", "b", "a", "visit", "visit", "use"])
    #expect(file.freeFunctions.contains { $0.name == "use" })
    #expect(file.typeFragments.contains { $0.name == "Local" })
    #expect(file.referencedMemberNames.contains("inside"))
}

@Test func readChainsKeepWriteBoundariesAndExplicitLabels() throws {
    let source = """
    func update(_ item: Thing) {
        item.a.b.c.d.e = item.a.b.c.d.f
        use(item.a.b.c.d.run(named:))
        use(\\Thing.a.b.c.d)
        change(&target)
    }
    """
    let file = try SourceParser.parse(source: source, path: "Update.swift").get()
    #expect(file.referencedPropertyNames == ["a", "b", "c", "d", "f"])
    #expect(file.referencedMemberSites["c"]?.count == 4)
    #expect(file.referencedMemberSites["e"] == nil)
    #expect(file.mutatedIdentifiers.contains("target"))
    let run = try #require(file.referencedMemberSites["run"]?.first)
    #expect(run.callSignature == CallSignature(labels: [.named("named")], dispatch: .instance, exactMatch: true))
}

@Test func physicalSpansIgnoreLineDirectivesAndCountMultilineTokens() throws {
    let lines = [
        "#sourceLocation(file: \"Other.swift\", line: 200)",
        "func run() {",
        "    /* début",
        "       fin */ emit(\"\"\"",
        "        hello",
        "        world",
        "        \"\"\")",
        "}",
        "#sourceLocation()",
    ]
    for separator in ["\n", "\r\n", "\r"] {
        let source = lines.joined(separator: separator)
        let file = try SourceParser.parse(source: source, path: "Text.swift").get()
        let function = try #require(file.freeFunctions.first)
        #expect(function.span.beginLine == 2)
        #expect(function.span.endLine == 8)
        #expect(function.span.effectiveLines == 6)
        #expect(function.usage.calls.map(\.line) == [4])
    }
}

@Test func repeatedLocalPathsKeepEachMemberSiteAndBinding() throws {
    let source = """
    func render(_ café: Builder) {
        café
            .step()
            .step()
            .step()
        use(café.part.part.part)
    }
    """
    let file = try SourceParser.parse(source: source, path: "Paths.swift").get()
    let function = try #require(file.freeFunctions.first)
    #expect(function.usage.unreadParameters.isEmpty)
    #expect(function.span.effectiveLines == 7)
    let calls = function.usage.calls
    #expect(calls.map(\.qualifiedName) == [
        "café\n        .step()\n        .step().step",
        "café\n        .step().step",
        "café.step", "use",
    ])
    #expect(calls.map(\.line) == [2, 2, 2, 6])
    #expect(file.referencedPropertyNames == ["part"])
    for name in ["step", "part"] {
        let sites = try #require(file.referencedMemberSites[name]).sorted { $0.offset < $1.offset }
        let offsets = source.ranges(of: name).map { source[..<$0.lowerBound].utf8.count }
        #expect(sites.map(\.offset) == offsets)
        #expect(sites.map(\.receiverTypeName) == ["Builder", nil, nil])
        #expect(sites.first?.receiverOriginOffset == "func render(_ ".utf8.count)
    }
}

@Test func emptyTrailingClosureIsNotAnEmptyArgumentList() throws {
    let source = """
    func run(_ b: Builder) {
        b.start().step{}.step().finish()
    }
    """
    let file = try SourceParser.parse(source: source, path: "Closure.swift").get()
    let function = try #require(file.freeFunctions.first)
    #expect(function.controlFlow == .closure(.empty))
    #expect(function.usage.calls.map(\.argumentCount) == [0, 0, 1, 0])
    let steps = try #require(file.referencedMemberSites["step"])
    #expect(steps.count == 2)
    #expect(steps.contains { $0.callSignature?.labels == [.trailingClosure] })
}

@Test func deepCallsReleaseTheSyntaxTreeAfterExtractingFacts() throws {
    let depth = 2048
    let source = "func walk(_ x: Node) { x" + String(repeating: ".visit()", count: depth) + " }"
    let file = try SourceParser.parse(source: source, path: "Deep.swift").get()
    let calls = try #require(file.freeFunctions.first).usage.calls
    #expect(calls.count == depth)
    #expect(calls.first?.qualifiedName == "x" + String(repeating: ".visit()", count: depth - 1) + ".visit")
    #expect(file.referencedMemberSites["visit"]?.count == depth)
}

@Test func spacingInEmptyCallsDoesNotChangeFacts() throws {
    func parse(_ closing: String) throws -> FileFacts {
        let source = "func run(_ box: Builder) {\n    box.a().b(\(closing)}"
        return try SourceParser.parse(source: source, path: "Box.swift").get()
    }
    let compact = try parse(")\n ")
    let spaced = try parse(" )\n")
    #expect(compact == spaced)
    let function = try #require(compact.freeFunctions.first)
    #expect(function.usage.calls.map(\.name) == ["b", "a"])
    #expect(function.usage.unreadParameters.isEmpty)
    #expect(function.controlFlow == .empty)
    #expect(compact.referencedMemberSites["a"]?.first?.receiverTypeName == "Builder")
}

@Test func ownerRelativeAliasStillWinsOverAParameterWithTheSameName() throws {
    let source = """
    struct Outer {
        struct Maker {
            typealias box = Maker
            func inspect(_ box: Builder, _ input: Builder) {
                box.build().finish()
                print(box.value.count)
                input.build().finish()
                print(input.value.count)
            }
        }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Maker.swift").get()
    let maker = try #require(file.typeFragments.first { $0.key.qualifiedName == "Outer.Maker" })
    let usage = try #require(maker.methods.first).usage
    #expect(usage.unreadParameters.map(\.name) == ["box"])
    #expect(usage.memberReferences.readMemberNames == ["value"])
    #expect(usage.memberReferences.calledMemberNames == ["build", "print"])
    #expect(usage.calls.map(\.qualifiedName) == [
        "box.build().finish", "box.build", "print", "input.build().finish", "input.build", "print",
    ])
}

@Test func deepOperandAndReadChainsKeepTheirInnermostSites() throws {
    let depth = 1536
    let visits = String(repeating: ".visit(1)", count: depth)
    let reads = String(repeating: ".next", count: depth)
    let source = "func walk(_ x: Node) { x\(visits).merge(source()\(reads)) }"
    let file = try SourceParser.parse(source: source, path: "Operands.swift").get()
    let function = try #require(file.freeFunctions.first)
    #expect(function.usage.calls.count == depth + 2)
    #expect(function.usage.calls.first?.name == "merge")
    #expect(function.usage.calls.first?.argumentCount == 1)
    #expect(function.usage.calls.last?.name == "source")
    #expect(file.referencedMemberSites["visit"]?.count == depth)
    #expect(file.referencedMemberSites["next"]?.count == depth)
}

@Test func sameTypePathsOnlyAttributeTheFirstLinkToTheOwner() throws {
    let depth = 2048
    let tail = String(repeating: ".next()", count: depth)
    let source = """
    struct Node {
        func visit(_ peer: Self) {
            peer.start()\(tail)
            peer.value.part
        }
    }
    """
    let file = try SourceParser.parse(source: source, path: "Peer.swift").get()
    let usage = try #require(file.typeFragments.first?.methods.first?.usage)
    #expect(usage.unreadParameters.isEmpty)
    #expect(usage.calls.count == depth + 1)
    #expect(usage.calls.last?.qualifiedName == "peer.start")
    #expect(usage.memberReferences.readMemberNames == ["value"])
    #expect(usage.memberReferences.calledMemberNames == ["start"])
    #expect(usage.memberReferences.calledMemberSignatures["start"] == [CallSignature(labels: [], dispatch: .instance)])
}

@Test func wrappedLocalMemberTargetsKeepTheirCallSignatures() throws {
    let source = """
    func run(_ box: Box) {
        (box.a.b)(value: 1)
        (box.a.b)?(other: 2)
        ((box.a.b))!(3)
        print(box.a.c)
    }
    """
    let file = try SourceParser.parse(source: source, path: "Targets.swift").get()
    let sites = try #require(file.referencedMemberSites["b"]).sorted { $0.offset < $1.offset }
    #expect(sites.map { $0.callSignature?.labels } == [[.named("value")], [.named("other")], [.unlabeled()]])
    #expect(file.referencedPropertyNames == ["a", "c"])
}
