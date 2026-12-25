import SwiftSyntax

struct FileReferenceSummary {
    var mutatedIdentifiers: Set<String> = []
    var mutatedQualifiedMembers: Set<String> = []
    var referencedMemberNames: Set<String> = []
    var referencedPropertyNames: Set<String> = []
    var typeQualifiedCalls: Set<String> = []
    var referencedMemberSites: [String: Set<CallSiteFact>] = [:]
    var typeQualifiedCallSites: [String: Set<CallSiteFact>] = [:]
}

enum FileReferenceScanner {
    static func scan(tree: SourceFileSyntax) -> FileReferenceSummary {
        var summary = FileReferenceSummary()
        walk(Syntax(tree), enclosingType: nil, into: &summary)
        return summary
    }

    private static func walk(
        _ node: Syntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        let nextOwner = updatedEnclosingType(for: node, current: enclosingType)
        if handlePureAssignment(node, enclosingType: nextOwner, into: &summary) {
            return
        }
        inspectNode(node, enclosingType: nextOwner, into: &summary)
        for child in node.children(viewMode: .sourceAccurate) {
            walk(child, enclosingType: nextOwner, into: &summary)
        }
    }

    private static func handlePureAssignment(
        _ node: Syntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) -> Bool {
        if let seq = node.as(SequenceExprSyntax.self) {
            let elements = Array(seq.elements)
            guard let eqIndex = elements.firstIndex(where: { $0.is(AssignmentExprSyntax.self) }) else {
                return false
            }
            FileMutationScanner.inspectMutation(node, enclosingType: enclosingType, into: &summary)
            for index in 0..<eqIndex {
                walkWriteTarget(Syntax(elements[index]), enclosingType: enclosingType, into: &summary)
            }
            for index in (eqIndex + 1)..<elements.count {
                walk(Syntax(elements[index]), enclosingType: enclosingType, into: &summary)
            }
            return true
        }
        if let infix = node.as(InfixOperatorExprSyntax.self), infix.operator.is(AssignmentExprSyntax.self) {
            FileMutationScanner.inspectMutation(node, enclosingType: enclosingType, into: &summary)
            walkWriteTarget(Syntax(infix.leftOperand), enclosingType: enclosingType, into: &summary)
            walk(Syntax(infix.rightOperand), enclosingType: enclosingType, into: &summary)
            return true
        }
        return false
    }

    private static func walkWriteTarget(
        _ node: Syntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        if let member = node.as(MemberAccessExprSyntax.self) {
            if let base = member.base {
                walk(Syntax(base), enclosingType: enclosingType, into: &summary)
            }
            return
        }
        if let tuple = node.as(TupleExprSyntax.self) {
            for elem in tuple.elements {
                walkWriteTarget(Syntax(elem.expression), enclosingType: enclosingType, into: &summary)
            }
            return
        }
        if let opt = node.as(OptionalChainingExprSyntax.self) {
            walkWriteTarget(Syntax(opt.expression), enclosingType: enclosingType, into: &summary)
            return
        }
        if let forced = node.as(ForceUnwrapExprSyntax.self) {
            walkWriteTarget(Syntax(forced.expression), enclosingType: enclosingType, into: &summary)
            return
        }
        walk(node, enclosingType: enclosingType, into: &summary)
    }

    private static func inspectNode(
        _ node: Syntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        if let member = node.as(MemberAccessExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
            let offset = member.declName.positionAfterSkippingLeadingTrivia.utf8Offset
            let site = CallReferenceScanner.directCallSite(for: member, offset: offset)
            summary.referencedMemberNames.insert(name)
            summary.referencedMemberSites[name, default: []].insert(site)
            if site.argumentCount == nil {
                summary.referencedPropertyNames.insert(name)
            }
            return
        }
        if let keyPath = node.as(KeyPathExprSyntax.self) {
            let offset = keyPath.positionAfterSkippingLeadingTrivia.utf8Offset
            for component in keyPath.components {
                if case .property(let prop) = component.component {
                    let name = SyntaxHelpers.normalizedIdentifier(prop.declName.baseName.text)
                    summary.referencedMemberNames.insert(name)
                    summary.referencedPropertyNames.insert(name)
                    summary.referencedMemberSites[name, default: []].insert(
                        CallSiteFact(offset: offset, argumentCount: nil)
                    )
                }
            }
            return
        }
        if let call = node.as(FunctionCallExprSyntax.self) {
            CallReferenceScanner.recordTypeQualifiedCall(call, into: &summary)
            return
        }
        FileMutationScanner.inspectMutation(node, enclosingType: enclosingType, into: &summary)
    }

    private static func updatedEnclosingType(for node: Syntax, current: String?) -> String? {
        guard let name = declaredTypeName(of: node) else { return current }
        if let current {
            return "\(current).\(name)"
        }
        return name
    }

    private static func declaredTypeName(of node: Syntax) -> String? {
        if let decl = node.as(ClassDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(decl.name.text) }
        if let decl = node.as(StructDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(decl.name.text) }
        if let decl = node.as(EnumDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(decl.name.text) }
        if let decl = node.as(ActorDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(decl.name.text) }
        if let decl = node.as(ProtocolDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(decl.name.text) }
        if let decl = node.as(ExtensionDeclSyntax.self) {
            return TypeAliasExtractor.namedType(from: decl.extendedType) ?? decl.extendedType.trimmedDescription
        }
        return nil
    }
}

private enum CallReferenceScanner {
    static func directCallSite(for member: MemberAccessExprSyntax, offset: Int) -> CallSiteFact {
        guard let innerCall = enclosingDirectCall(of: Syntax(member)) else {
            return CallSiteFact(offset: offset, argumentCount: nil)
        }
        let argCount = callArgumentCount(innerCall)
        let curriedCount: Int?
        if let base = member.base, qualifiedTypePrefix(of: base) != nil {
            curriedCount = enclosingCurriedCallArgumentCount(for: innerCall)
        } else {
            curriedCount = nil
        }
        return CallSiteFact(
            offset: offset,
            argumentCount: argCount,
            curriedArgumentCount: curriedCount
        )
    }

    private static func enclosingDirectCall(of node: Syntax) -> FunctionCallExprSyntax? {
        var current = node
        while let parent = current.parent {
            if let call = parent.as(FunctionCallExprSyntax.self) {
                return call.calledExpression.id == current.id ? call : nil
            }
            if let next = transparentCallWrapper(parent: parent) {
                current = next
                continue
            }
            return nil
        }
        return nil
    }

    private static func enclosingCurriedCallArgumentCount(for innerCall: FunctionCallExprSyntax) -> Int? {
        guard isSingleUnlabeledArgumentCall(innerCall),
              let outerCall = enclosingDirectCall(of: Syntax(innerCall)) else {
            return nil
        }
        return callArgumentCount(outerCall)
    }

    private static func isSingleUnlabeledArgumentCall(_ call: FunctionCallExprSyntax) -> Bool {
        call.arguments.count == 1
            && call.arguments.first?.label == nil
            && call.trailingClosure == nil
            && call.additionalTrailingClosures.isEmpty
    }

    private static func callArgumentCount(_ call: FunctionCallExprSyntax) -> Int {
        call.arguments.count
            + (call.trailingClosure == nil ? 0 : 1)
            + call.additionalTrailingClosures.count
    }

    private static func transparentCallWrapper(parent: Syntax) -> Syntax? {
        if parent.is(OptionalChainingExprSyntax.self) || parent.is(ForceUnwrapExprSyntax.self) {
            return parent
        }
        if let elem = parent.as(LabeledExprSyntax.self),
           elem.label == nil,
           let list = elem.parent?.as(LabeledExprListSyntax.self),
           list.count == 1,
           let tuple = list.parent?.as(TupleExprSyntax.self) {
            return Syntax(tuple)
        }
        return nil
    }

    static func recordTypeQualifiedCall(
        _ call: FunctionCallExprSyntax,
        into summary: inout FileReferenceSummary
    ) {
        guard let member = ExprUnwrapper.unwrapParentheses(call.calledExpression).as(MemberAccessExprSyntax.self),
              let base = member.base,
              let typePrefix = qualifiedTypePrefix(of: base) else {
            return
        }
        let memberName = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        let qualified = "\(typePrefix).\(memberName)"
        let offset = member.declName.positionAfterSkippingLeadingTrivia.utf8Offset
        let curriedCount = enclosingCurriedCallArgumentCount(for: call)
        summary.typeQualifiedCalls.insert(qualified)
        summary.typeQualifiedCallSites[qualified, default: []].insert(
            CallSiteFact(
                offset: offset,
                argumentCount: callArgumentCount(call),
                curriedArgumentCount: curriedCount
            )
        )
    }

    private static func qualifiedTypePrefix(of expr: ExprSyntax) -> String? {
        let unwrapped = ExprUnwrapper.unwrapParentheses(expr)
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
            guard let first = name.first, first.isUppercase else { return nil }
            return name
        }
        if let member = unwrapped.as(MemberAccessExprSyntax.self),
           let base = member.base,
           let parent = qualifiedTypePrefix(of: base) {
            let leaf = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
            guard let first = leaf.first, first.isUppercase else { return nil }
            return "\(parent).\(leaf)"
        }
        return nil
    }
}

enum FileMutationScanner {
    private static let compoundAssignmentOps: Set<String> = [
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=",
        "&+=", "&-=", "&*=",
    ]

    static func inspectMutation(
        _ node: Syntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        if let seq = node.as(SequenceExprSyntax.self) {
            scanSequenceMutation(seq, enclosingType: enclosingType, into: &summary)
            return
        }
        if let infix = node.as(InfixOperatorExprSyntax.self), isMutationOperator(infix.operator) {
            recordMutation(of: infix.leftOperand, enclosingType: enclosingType, into: &summary)
            return
        }
        if let inOut = node.as(InOutExprSyntax.self) {
            recordMutation(of: inOut.expression, enclosingType: enclosingType, into: &summary)
        }
    }

    private static func scanSequenceMutation(
        _ seq: SequenceExprSyntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        let elements = Array(seq.elements)
        guard let opIndex = elements.firstIndex(where: isMutationOperator) else { return }
        for index in 0..<opIndex {
            recordMutation(of: elements[index], enclosingType: enclosingType, into: &summary)
        }
    }

    private static func isMutationOperator(_ expr: ExprSyntax) -> Bool {
        if expr.is(AssignmentExprSyntax.self) {
            return true
        }
        if let binary = expr.as(BinaryOperatorExprSyntax.self) {
            return compoundAssignmentOps.contains(binary.operator.text)
        }
        return false
    }

    private static func recordMutation(
        of expr: ExprSyntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        if let ref = expr.as(DeclReferenceExprSyntax.self) {
            let raw = ref.baseName.text
            if raw != "self" {
                let name = SyntaxHelpers.normalizedIdentifier(raw)
                summary.mutatedIdentifiers.insert(name)
                if let enclosingType {
                    summary.mutatedQualifiedMembers.insert("\(enclosingType).\(name)")
                }
            }
            return
        }
        if let member = expr.as(MemberAccessExprSyntax.self) {
            recordMemberMutation(member, enclosingType: enclosingType, into: &summary)
            return
        }
        recordWrappedMutation(of: expr, enclosingType: enclosingType, into: &summary)
    }

    private static func recordMemberMutation(
        _ member: MemberAccessExprSyntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        let memberName = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        guard let rawBase = member.base else { return }
        let base = ExprUnwrapper.unwrapParentheses(rawBase)
        if let baseRef = base.as(DeclReferenceExprSyntax.self) {
            recordDirectBaseMutation(
                rawBaseName: baseRef.baseName.text,
                memberName: memberName,
                enclosingType: enclosingType,
                into: &summary
            )
            return
        }
        if let nested = base.as(MemberAccessExprSyntax.self) {
            summary.mutatedQualifiedMembers.insert("\(nested.trimmedDescription).\(memberName)")
            recordMemberMutation(nested, enclosingType: enclosingType, into: &summary)
        }
    }

    private static func recordDirectBaseMutation(
        rawBaseName: String,
        memberName: String,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        if rawBaseName == "Self" || rawBaseName == "self" {
            if let enclosingType {
                summary.mutatedQualifiedMembers.insert("\(enclosingType).\(memberName)")
            }
            return
        }
        let baseName = SyntaxHelpers.normalizedIdentifier(rawBaseName)
        summary.mutatedQualifiedMembers.insert("\(baseName).\(memberName)")
        if let first = baseName.first, first.isLowercase {
            summary.mutatedIdentifiers.insert(baseName)
        } else if let enclosingType {
            summary.mutatedQualifiedMembers.insert("\(enclosingType).\(baseName).\(memberName)")
        }
    }

    private static func recordWrappedMutation(
        of expr: ExprSyntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        if let sub = expr.as(SubscriptCallExprSyntax.self) {
            recordMutation(of: sub.calledExpression, enclosingType: enclosingType, into: &summary)
            return
        }
        if let tuple = expr.as(TupleExprSyntax.self) {
            for elem in tuple.elements {
                recordMutation(of: elem.expression, enclosingType: enclosingType, into: &summary)
            }
            return
        }
        if let opt = expr.as(OptionalChainingExprSyntax.self) {
            recordMutation(of: opt.expression, enclosingType: enclosingType, into: &summary)
            return
        }
        if let forced = expr.as(ForceUnwrapExprSyntax.self) {
            recordMutation(of: forced.expression, enclosingType: enclosingType, into: &summary)
        }
    }
}
