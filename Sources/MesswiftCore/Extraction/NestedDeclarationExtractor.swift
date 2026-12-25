import SwiftSyntax

enum NestedDeclarationExtractor {
    static func extract(
        from statements: CodeBlockItemListSyntax?,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        guard let statements else { return }
        walk(Syntax(statements), context: context, accumulator: &accumulator)
    }

    static func extract(
        from accessorBlock: AccessorBlockSyntax?,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        guard let accessorBlock else { return }
        switch accessorBlock.accessors {
        case .getter(let statements):
            extract(from: statements, context: context, accumulator: &accumulator)
        case .accessors(let list):
            for accessor in list {
                extract(from: accessor.body?.statements, context: context, accumulator: &accumulator)
            }
        }
    }

    private static func walk(
        _ node: Syntax,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        if let fn = node.as(FunctionDeclSyntax.self) {
            let (facts, _) = CallableExtractor.extractFunction(
                fn,
                ownerKey: nil,
                defaultAccess: .private,
                context: context
            )
            accumulator.freeFunctions.append(facts)
            extract(from: fn.body?.statements, context: context, accumulator: &accumulator)
            return
        }
        if let decl = node.as(DeclSyntax.self),
           let header = TypeHeaderFactory.make(from: decl, parentPrefix: nil, context: context),
           !header.isExtension {
            let scopeID = "\(context.path)#local:\(header.span.beginLine)"
            TypeFragmentBuilder.build(
                header: header,
                localScopeID: scopeID,
                context: context,
                accumulator: &accumulator
            )
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            walk(child, context: context, accumulator: &accumulator)
        }
    }
}
