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
    private let uniform: Bool

    init?(_ node: RawSyntax, start: Int) {
        calls = node.kind == .functionCallExpr
        var current = node
        var links: [Link] = []
        var names = MemberSpellings()
        while current.kind == node.kind {
            guard let target = RawMemberAccessExprSyntax(pathLink: current), let base = target.base,
                  let link = Link(member: target, base: base, start: start, names: &names) else { return nil }
            links.append(link)
            current = base.raw
        }
        guard links.count > 1, let variable = Self.variable(current) else { return nil }
        self.root = variable.name
        self.start = start + variable.trivia
        self.end = start + node.byteLength
        self.links = links
        self.uniform = names.uniform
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
        guard state.resolve(root) != nil else { return false }
        guard let owner = state.ownerType else { return true }
        guard state.typeAliases[root] == nil else { return false }
        return !state.index.memberPaths.canStartTypePath(root, owner: owner)
    }

    func scan(into state: inout UsageScopeState) -> Bool {
        guard isLocal(state), let first = links.last else { return false }
        let sameType = state.ownerType != nil && state.sameTypes.contains(root)
        if calls {
            appendCalls(first: first, sameType: sameType, into: &state)
        } else if sameType {
            state.markTypeMemberRead(first.name)
        }
        state.markIdentifierRead(root)
        return true
    }

    private func appendCalls(first: Link, sameType: Bool, into state: inout UsageScopeState) {
        let line = state.index.converter.location(for: AbsolutePosition(utf8Offset: start)).line
        if !state.captureOuterOnly, let outer = links.first {
            appendResults(from: outer, line: line, into: &state)
        }
        let path = root + "." + first.name
        if sameType {
            state.markTypeMemberCall(
                name: first.name, qualifiedName: .path(path), line: line,
                signature: CallSignature(labels: [], dispatch: .instance)
            )
        } else if !state.captureOuterOnly {
            state.calls.append(CallFact(name: first.name, qualifiedName: path, line: line, isSelfCall: false))
        }
    }

    private func appendResults(from outer: Link, line: Int, into state: inout UsageScopeState) {
        let receivers = state.index.receiver(from: start, to: outer.receiverEnd)
        if state.calls.count <= links.count {
            state.calls.reserveCapacity(state.calls.count + links.count)
        }
        let suffix = uniform ? "." + outer.name : nil
        for link in links.dropLast() {
            let target = CallName.expression(receivers.prefix(link.receiverEnd - start), suffix: suffix ?? ("." + link.name))
            state.calls.append(CallFact(
                name: link.name, qualifiedName: target, line: line, isSelfCall: false, argumentCount: 0
            ))
        }
    }

    func record(scope: FileWalkScope, into summary: inout FileReferenceSummary) {
        let signature: CallSignature? = calls ? CallSignature(labels: [], dispatch: .instance) : nil
        guard let head = links.last else { return }
        let binding = scope.localBindings.types[root]
        let rootSite = CallSiteFact(
            offset: head.offset, callSignature: signature,
            receiverTypeName: binding?.typeName, receiverOriginOffset: binding?.originOffset
        )
        if !calls { summary.referencedPropertyNames.insert(head.name) }
        if uniform {
            Self.insert(links.dropLast(), rootSite, into: &summary.referencedMemberSites[head.name, default: []])
            return
        }
        summary.referencedMemberSites[head.name, default: []].insert(rootSite)
        for link in links.dropLast().reversed() {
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

private extension RawMemberAccessExprSyntax {
    init?(pathLink node: RawSyntax) {
        guard let call = RawFunctionCallExprSyntax(node) else {
            self.init(node)
            return
        }
        let target = call.calledExpression
        // A closing parenthesis distinguishes () from an equally short trailing closure, {}.
        guard call.rightParen != nil, target.raw.byteLength + 2 == node.byteLength else { return nil }
        self.init(target)
    }
}

private struct MemberSpellings {
    private var first: (text: SyntaxText, name: String)?
    private(set) var uniform = true

    mutating func name(for text: SyntaxText) -> String {
        if uniform, let first {
            if first.text == text { return first.name }
            uniform = false
        }
        let name = text.first == UInt8(ascii: "`") ? SyntaxHelpers.normalizedIdentifier(text.description) : text.description
        if uniform { first = (text, name) }
        return name
    }
}

private extension MemberPath.Link {
    init?(member: RawMemberAccessExprSyntax, base: RawExprSyntax, start: Int, names: inout MemberSpellings) {
        let period = member.period
        let text = member.declName.baseName.tokenText
        let end = base.raw.byteLength
        let width = period.byteLength
        // The only permitted trivia belongs to the front of the dot.
        guard period.tokenView.trailingTriviaByteLength == 0,
              end + width + text.count == member.raw.byteLength else { return nil }
        self.init(
            name: names.name(for: text),
            offset: start + end + width,
            receiverEnd: start + end
        )
    }
}
