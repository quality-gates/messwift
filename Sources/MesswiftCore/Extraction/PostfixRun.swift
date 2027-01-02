@_spi(RawSyntax) import SwiftSyntax

extension FunctionCallExprSyntax {
    var hasOperands: Bool {
        withExtendedLifetime(self) { RawFunctionCallExprSyntax(raw)?.hasOperands != false }
    }
}

private extension RawFunctionCallExprSyntax {
    var hasOperands: Bool {
        arguments.raw.byteLength != 0 || trailingClosure != nil || additionalTrailingClosures.raw.byteLength != 0
    }

    var isMethodResult: Bool {
        RawMemberAccessExprSyntax(calledExpression)?.base?.raw.kind == .functionCallExpr
    }
}

final class PostfixRuns {
    private var entries: [SyntaxIdentifier: PostfixRun] = [:]
    private var bases: [(outer: SyntaxIdentifier, node: Syntax)] = []

    subscript(id: SyntaxIdentifier) -> PostfixRun? { entries[id] }

    func record(_ run: PostfixRun, for id: SyntaxIdentifier) {
        if case .chain(let chain) = run {
            bases.append((id, Syntax(chain.base)))
        }
        entries[id] = run
    }

    deinit {
        // Each typed node owns its parent. Release nested runs first, then
        // drop one link at a time instead of recursing through the entire chain.
        entries.removeAll()
        while var base = bases.popLast() {
            while base.node.id != base.outer, let parent = base.node.parent {
                base.node = parent
            }
        }
    }
}

// File references need every site. Control flow needs only the base. Usage
// also needs the calls, in outer-to-inner order, with their source ranges.
enum PostfixRun {
    case path(MemberPath)
    case chain(PostfixChain)

    func scan(into state: inout UsageScopeState) -> Bool {
        switch self {
        case .path(let path): return path.scan(into: &state)
        case .chain(let chain): return chain.scan(into: &state)
        }
    }
}

struct PostfixChain {
    struct Method {
        let name: String
        let receiverEnd: Int
        let argumentCount: Int
    }

    let base: ExprSyntax
    let methods: [Method]
    let operands: [FunctionCallExprSyntax]

    func scan(into state: inout UsageScopeState) -> Bool {
        if methods.isEmpty {
            // A member alias or nested owner can match a prefix of a read.
            if let type = state.ownerType, type.unicodeScalars.contains(".") || state.index.memberPaths.removableComponents > 0 {
                return false
            }
        } else if !state.captureOuterOnly {
            let start = state.index.start(of: base)
            let line = state.index.converter.location(for: start).line
            for method in methods {
                let bytes = state.index.receiver(from: start.utf8Offset, to: method.receiverEnd)
                state.calls.append(CallFact(
                    name: method.name,
                    qualifiedName: .expression(bytes, suffix: "." + method.name),
                    line: line,
                    isSelfCall: false,
                    argumentCount: method.argumentCount
                ))
            }
        }
        UsageExprScanner.scanRead(base, state: &state)
        for call in operands.reversed() {
            UsageExprScanner.scanOperands(call, state: &state)
        }
        return true
    }
}

extension FileReferenceSummary {
    mutating func peelCalls(_ outer: FunctionCallExprSyntax) -> FunctionCallExprSyntax {
        var call = outer
        var methods: [PostfixChain.Method] = []
        var operands: [FunctionCallExprSyntax] = []
        while let step = PostfixStep.method(call),
              let receiver = call.calledExpression.as(MemberAccessExprSyntax.self)?.base?.as(FunctionCallExprSyntax.self) {
            let signature: CallSignature
            if step.hasOperands {
                signature = CallArgumentExtractor.signature(of: call, dispatch: .instance)
                operands.append(call)
            } else {
                signature = CallSignature(labels: [], dispatch: .instance)
            }
            record(step, signature: signature)
            methods.append(PostfixChain.Method(
                name: step.name,
                receiverEnd: step.receiverEnd,
                argumentCount: signature.argumentCount
            ))
            call = receiver
        }
        if !methods.isEmpty {
            let chain = PostfixChain(base: ExprSyntax(call), methods: methods, operands: operands)
            runs.record(.chain(chain), for: outer.id)
        }
        return call
    }

    mutating func peelReads(_ outer: MemberAccessExprSyntax) -> MemberAccessExprSyntax {
        var member = outer
        while let step = PostfixStep.property(member), let parent = member.base?.as(MemberAccessExprSyntax.self) {
            record(step, signature: nil)
            referencedPropertyNames.insert(step.name)
            member = parent
        }
        if member.id != outer.id {
            let chain = PostfixChain(base: ExprSyntax(member), methods: [], operands: [])
            runs.record(.chain(chain), for: outer.id)
        }
        return member
    }

    private mutating func record(_ step: PostfixStep, signature: CallSignature?) {
        referencedMemberSites[step.name, default: []].insert(CallSiteFact(offset: step.offset, callSignature: signature))
    }
}

private struct PostfixStep {
    let name: String
    let offset: Int
    let receiverEnd: Int
    let hasOperands: Bool

    private init(_ target: RawMemberAccessExprSyntax, base: RawExprSyntax, start: Int, call: RawFunctionCallExprSyntax? = nil) {
        hasOperands = call?.hasOperands == true
        let token = target.declName.baseName
        name = SyntaxHelpers.normalizedIdentifier(token.tokenText.description)
        let end = start + base.raw.byteLength
        receiverEnd = call == nil ? end : end - base.raw.trailingTriviaByteLength
        offset = end + target.period.byteLength + token.leadingTriviaByteLength
    }

    static func method(_ call: FunctionCallExprSyntax) -> Self? {
        withExtendedLifetime(call) {
            guard let raw = RawFunctionCallExprSyntax(call.raw),
                  let target = RawMemberAccessExprSyntax(raw.calledExpression), target.declName.argumentNames == nil,
                  let base = target.base, RawFunctionCallExprSyntax(base)?.isMethodResult == true else { return nil }
            return Self(target, base: base, start: call.position.utf8Offset, call: raw)
        }
    }

    static func property(_ member: MemberAccessExprSyntax) -> Self? {
        withExtendedLifetime(member) {
            guard let raw = RawMemberAccessExprSyntax(member.raw), raw.declName.argumentNames == nil,
                  let base = raw.base, let parent = RawMemberAccessExprSyntax(base),
                  parent.base?.raw.kind == .memberAccessExpr else { return nil }
            let name = SyntaxHelpers.normalizedIdentifier(parent.declName.baseName.tokenText.description)
            guard name.first?.isUppercase != true else { return nil }
            return Self(raw, base: base, start: member.position.utf8Offset)
        }
    }
}
