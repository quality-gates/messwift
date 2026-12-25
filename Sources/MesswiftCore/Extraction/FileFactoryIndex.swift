import SwiftSyntax

struct FactoryResult {
    let binding: ReceiverTypeBinding
    let labels: [String]

    func match(_ call: FunctionCallExprSyntax) -> ReceiverTypeBinding? {
        guard call.trailingClosure == nil else { return nil }
        let actual = call.arguments.map { SyntaxHelpers.normalizedIdentifier($0.label?.text ?? "_") }
        return labels == actual ? binding : nil
    }
}

private final class FactoryShadowVisitor: SyntaxVisitor {
    var results: [String: FactoryResult] = [:]

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let name = SyntaxHelpers.normalizedIdentifier(node.name.text)
        if results[name]?.binding.originOffset != node.name.positionAfterSkippingLeadingTrivia.utf8Offset {
            results.removeValue(forKey: name)
        }
        return .visitChildren
    }

    override func visit(_ node: EnumCaseElementSyntax) -> SyntaxVisitorContinueKind {
        results.removeValue(forKey: SyntaxHelpers.normalizedIdentifier(node.name.text))
        return .visitChildren
    }

    override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
        results.removeValue(forKey: SyntaxHelpers.normalizedIdentifier(node.name.text))
        return .skipChildren
    }

    override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind {
        results.removeValue(forKey: SyntaxHelpers.normalizedIdentifier(node.identifier.text))
        return .skipChildren
    }
}

enum FileFactoryIndex {
    static func results(in tree: SourceFileSyntax) -> [String: FactoryResult] {
        let visitor = FactoryShadowVisitor(viewMode: .sourceAccurate)
        for item in tree.statements {
            guard case .decl(let decl) = item.item,
                  let function = decl.as(FunctionDeclSyntax.self),
                  function.genericParameterClause == nil,
                  let result = function.signature.returnClause?.type,
                  let name = TypeAliasExtractor.namedType(from: result) else { continue }
            let key = SyntaxHelpers.normalizedIdentifier(function.name.text)
            let binding = ReceiverTypeBinding(
                typeName: name,
                originOffset: function.name.positionAfterSkippingLeadingTrivia.utf8Offset
            )
            let labels = function.signature.parameterClause.parameters.map {
                SyntaxHelpers.normalizedIdentifier($0.firstName.text)
            }
            visitor.results[key] = FactoryResult(binding: binding, labels: labels)
        }
        // A local declaration, member or overload can change unqualified lookup.
        if !visitor.results.isEmpty { visitor.walk(tree) }
        return visitor.results
    }
}
