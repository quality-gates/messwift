import SwiftSyntax

enum NestedDeclarationExtractor {
    static func extract(
        from statements: CodeBlockItemListSyntax?,
        enclosingOwnerKey: TypeKey? = nil,
        enclosingShadows: Set<String> = [],
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        guard let statements else { return }
        walkBlock(
            statements,
            enclosingOwnerKey: enclosingOwnerKey,
            enclosingShadows: enclosingShadows,
            context: context,
            accumulator: &accumulator
        )
    }

    static func extract(
        from accessorBlock: AccessorBlockSyntax?,
        enclosingOwnerKey: TypeKey? = nil,
        enclosingShadows: Set<String> = [],
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        guard let accessorBlock else { return }
        switch accessorBlock.accessors {
        case .getter(let statements):
            extract(
                from: statements,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
        case .accessors(let list):
            for accessor in list {
                extract(
                    from: accessor.body?.statements,
                    enclosingOwnerKey: enclosingOwnerKey,
                    enclosingShadows: enclosingShadows,
                    context: context,
                    accumulator: &accumulator
                )
            }
        }
    }

    private static func walkBlock(
        _ statements: CodeBlockItemListSyntax,
        enclosingOwnerKey: TypeKey?,
        enclosingShadows: Set<String>,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        var shadows = enclosingShadows
        for item in statements {
            if case .decl(let decl) = item.item, let fn = decl.as(FunctionDeclSyntax.self) {
                shadows.insert(SyntaxHelpers.normalizedIdentifier(fn.name.text))
            }
        }
        for item in statements {
            if case .decl(let decl) = item.item, let variable = decl.as(VariableDeclSyntax.self) {
                collectVariableShadows(variable, converter: context.converter, into: &shadows)
            }
            walk(
                Syntax(item),
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: shadows,
                context: context,
                accumulator: &accumulator
            )
        }
    }

    private static func walk(
        _ node: Syntax,
        enclosingOwnerKey: TypeKey?,
        enclosingShadows: Set<String>,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        if let fn = node.as(FunctionDeclSyntax.self) {
            let (facts, _) = CallableExtractor.extractNestedFunction(
                fn,
                enclosingOwnerKey: enclosingOwnerKey,
                outerShadows: enclosingShadows,
                context: context
            )
            accumulator.freeFunctions.append(facts)
            let nestedParams = Set(facts.signature.parameters.filter { !$0.isWildcard }.map(\.name))
            extract(
                from: fn.body?.statements,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: enclosingShadows.union(nestedParams),
                context: context,
                accumulator: &accumulator
            )
            return
        }
        if let decl = node.as(DeclSyntax.self),
           let header = TypeHeaderFactory.make(from: decl, parentPrefix: nil, context: context),
           !header.isExtension {
            let offset = decl.positionAfterSkippingLeadingTrivia.utf8Offset
            let scopeID = "\(context.path)#local:\(offset)"
            TypeFragmentBuilder.build(
                header: header,
                localScopeID: scopeID,
                context: context,
                accumulator: &accumulator
            )
            return
        }
        if let block = node.as(CodeBlockItemListSyntax.self) {
            walkBlock(
                block,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            walk(
                child,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
        }
    }

    private static func collectVariableShadows(
        _ variable: VariableDeclSyntax,
        converter: SourceLocationConverter,
        into shadows: inout Set<String>
    ) {
        for binding in variable.bindings {
            for (name, _) in PatternNameExtractor.names(from: binding.pattern, converter: converter) {
                shadows.insert(name)
            }
        }
    }
}
