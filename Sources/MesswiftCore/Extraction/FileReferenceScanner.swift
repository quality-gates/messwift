import SwiftSyntax

struct FileReferenceSummary {
    var mutatedIdentifiers: Set<String> = []
    var mutatedQualifiedMembers: Set<String> = []
    var referencedMemberNames: Set<String> = []
    var typeQualifiedCalls: Set<String> = []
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
        inspectNode(node, enclosingType: nextOwner, into: &summary)
        for child in node.children(viewMode: .sourceAccurate) {
            walk(child, enclosingType: nextOwner, into: &summary)
        }
    }

    private static func inspectNode(
        _ node: Syntax,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        if let member = node.as(MemberAccessExprSyntax.self) {
            summary.referencedMemberNames.insert(member.declName.baseName.text)
            return
        }
        if let keyPath = node.as(KeyPathExprSyntax.self) {
            for component in keyPath.components {
                if case .property(let prop) = component.component {
                    summary.referencedMemberNames.insert(prop.declName.baseName.text)
                }
            }
            return
        }
        if let call = node.as(FunctionCallExprSyntax.self) {
            recordTypeQualifiedCall(call, into: &summary)
            return
        }
        FileMutationScanner.inspectMutation(node, enclosingType: enclosingType, into: &summary)
    }

    private static func recordTypeQualifiedCall(
        _ call: FunctionCallExprSyntax,
        into summary: inout FileReferenceSummary
    ) {
        guard let member = call.calledExpression.as(MemberAccessExprSyntax.self),
              let base = member.base else {
            return
        }
        let memberName = member.declName.baseName.text
        if let ref = base.as(DeclReferenceExprSyntax.self),
           let first = ref.baseName.text.first,
           first.isUppercase {
            summary.typeQualifiedCalls.insert("\(ref.baseName.text).\(memberName)")
        }
    }

    private static func updatedEnclosingType(for node: Syntax, current: String?) -> String? {
        guard let name = declaredTypeName(of: node) else { return current }
        if let current {
            return "\(current).\(name)"
        }
        return name
    }

    private static func declaredTypeName(of node: Syntax) -> String? {
        if let decl = node.as(ClassDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(StructDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(EnumDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(ActorDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(ProtocolDeclSyntax.self) { return decl.name.text }
        if let decl = node.as(ExtensionDeclSyntax.self) { return decl.extendedType.trimmedDescription }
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
            let name = ref.baseName.text
            summary.mutatedIdentifiers.insert(name)
            if let enclosingType, name != "self" {
                summary.mutatedQualifiedMembers.insert("\(enclosingType).\(name)")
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
        let memberName = member.declName.baseName.text
        guard let base = member.base else { return }
        if let baseRef = base.as(DeclReferenceExprSyntax.self) {
            recordDirectBaseMutation(
                baseName: baseRef.baseName.text,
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
        baseName: String,
        memberName: String,
        enclosingType: String?,
        into summary: inout FileReferenceSummary
    ) {
        if baseName == "Self" || baseName == "self" {
            if let enclosingType {
                summary.mutatedQualifiedMembers.insert("\(enclosingType).\(memberName)")
            }
            return
        }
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
