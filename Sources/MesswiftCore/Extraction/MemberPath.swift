@_spi(RawSyntax) import SwiftSyntax

// Plain variable paths have no subexpressions to visit. Lower them during
// indexing so the other passes need no parent-linked syntax nodes.
struct MemberPath {
    struct Link {
        let name: String
        let offset: Int
        let receiverEnd: Int
    }

    let root: String
    let start: Int
    let end: Int
    let calls: Bool
    let links: [Link]

    init?(_ node: RawSyntax, start: Int) {
        calls = node.kind == .functionCallExpr
        var current = node
        var links: [Link] = []
        while current.kind == node.kind {
            guard let target = Self.target(current), let base = target.base,
                  let link = Link(member: target, base: base, start: start) else { return nil }
            links.append(link)
            current = base.raw
        }
        guard links.count > 1, let variable = Self.variable(current) else { return nil }
        self.root = variable.name
        self.start = start + variable.trivia
        self.end = start + node.byteLength
        self.links = links
    }

    private static func target(_ node: RawSyntax) -> RawMemberAccessExprSyntax? {
        guard let call = RawFunctionCallExprSyntax(node) else { return RawMemberAccessExprSyntax(node) }
        let target = call.calledExpression
        // A closing parenthesis distinguishes () from an equally short trailing closure, {}.
        guard call.rightParen != nil, target.raw.byteLength + 2 == node.byteLength else { return nil }
        return RawMemberAccessExprSyntax(target)
    }

    private static func variable(_ node: RawSyntax) -> (name: String, trivia: Int)? {
        guard let token = RawDeclReferenceExprSyntax(node)?.baseName.tokenView else { return nil }
        let name = token.rawText.description
        let trivia = token.leadingTriviaByteLength
        guard name != "self", name != "_", name.first?.isUppercase == false,
              !name.hasPrefix("`"), trivia + name.utf8.count == node.byteLength else { return nil }
        return (name, trivia)
    }

    private func isLocal(_ state: UsageScopeState) -> Bool {
        guard state.resolve(root) != nil, !state.sameTypes.contains(root) else { return false }
        guard let owner = state.ownerType else { return true }
        guard state.typeAliases[root] == nil else { return false }
        return !state.index.memberPaths.canStartTypePath(root, owner: owner)
    }

    func scan(into state: inout UsageScopeState) -> Bool {
        guard isLocal(state) else { return false }
        if calls && !state.captureOuterOnly {
            appendCalls(into: &state)
        }
        state.markIdentifierRead(root)
        return true
    }

    private func appendCalls(into state: inout UsageScopeState) {
        guard let first = links.last, let last = links.first else { return }
        let line = state.index.converter.location(for: AbsolutePosition(utf8Offset: start)).line
        let receivers = state.index.receiver(from: start, to: last.receiverEnd)
        if state.calls.count <= links.count {
            state.calls.reserveCapacity(state.calls.count + links.count)
        }
        for link in links.dropLast() {
            let target = CallName.expression(receivers.prefix(link.receiverEnd - start), suffix: "." + link.name)
            state.calls.append(CallFact(
                name: link.name, qualifiedName: target, line: line, isSelfCall: false, argumentCount: 0
            ))
        }
        state.calls.append(CallFact(name: first.name, qualifiedName: root + "." + first.name, line: line, isSelfCall: false))
    }

    func record(scope: FileWalkScope, into summary: inout FileReferenceSummary) {
        let signature: CallSignature? = calls ? CallSignature(labels: [], dispatch: .instance) : nil
        // The outer read still needs its surrounding syntax (for example a curried call).
        let sites = links.dropFirst(calls ? 0 : 1)
        guard let head = sites.last else { return }
        let binding = scope.localBindings.types[root]
        let rootSite = CallSiteFact(
            offset: head.offset, callSignature: signature,
            receiverTypeName: binding?.typeName, receiverOriginOffset: binding?.originOffset
        )
        if !calls { summary.referencedPropertyNames.insert(head.name) }
        if sites.allSatisfy({ $0.name == head.name }) {
            Self.insert(sites.dropLast(), rootSite, into: &summary.referencedMemberSites[head.name, default: []])
            return
        }
        summary.referencedMemberSites[head.name, default: []].insert(rootSite)
        for link in sites.dropLast().reversed() {
            let site = CallSiteFact(offset: link.offset, callSignature: signature)
            summary.referencedMemberSites[link.name, default: []].insert(site)
            if !calls { summary.referencedPropertyNames.insert(link.name) }
        }
    }

    private static func insert(_ links: ArraySlice<Link>, _ first: CallSiteFact, into sites: inout Set<CallSiteFact>) {
        if sites.count <= links.count {
            sites.reserveCapacity(sites.count + links.count + 1)
        }
        sites.insert(first)
        for link in links {
            sites.insert(CallSiteFact(offset: link.offset, callSignature: first.callSignature))
        }
    }
}

extension MemberPath.Link {
    init?(member: RawMemberAccessExprSyntax, base: RawExprSyntax, start: Int) {
        let period = member.period
        let text = member.declName.baseName.tokenText
        let end = base.raw.byteLength
        let width = period.byteLength
        // The only permitted trivia belongs to the front of the dot.
        guard period.tokenView.trailingTriviaByteLength == 0,
              end + width + text.count == member.raw.byteLength else { return nil }
        self.init(
            name: text.first == UInt8(ascii: "`") ? SyntaxHelpers.normalizedIdentifier(text.description) : text.description,
            offset: start + end + width,
            receiverEnd: start + end
        )
    }
}

extension FileReferenceSummary {
    mutating func consume(_ node: some ExprSyntaxProtocol, scope: FileWalkScope) -> Bool {
        guard let path = targets.paths[node.position.utf8Offset], path.end == node.endPosition.utf8Offset,
              path.calls == (node.kind == .functionCallExpr), scope.localBindings.names.contains(path.root) else { return false }
        runs.record(.path(path), for: node.id)
        path.record(scope: scope, into: &self)
        return true
    }
}
