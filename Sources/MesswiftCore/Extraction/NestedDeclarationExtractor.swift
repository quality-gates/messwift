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
            NestedShadowCollector.collectStatementShadows(item, converter: context.converter, into: &shadows)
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
        let nextShadows = enclosingShadows.union(
            NestedShadowCollector.scopedShadows(for: node, converter: context.converter)
        )
        for child in node.children(viewMode: .sourceAccurate) {
            walk(
                child,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: nextShadows,
                context: context,
                accumulator: &accumulator
            )
        }
    }
}

private enum NestedShadowCollector {
    static func collectStatementShadows(
        _ item: CodeBlockItemSyntax,
        converter: SourceLocationConverter,
        into shadows: inout Set<String>
    ) {
        if case .decl(let decl) = item.item, let variable = decl.as(VariableDeclSyntax.self) {
            for binding in variable.bindings {
                for (name, _) in PatternNameExtractor.names(from: binding.pattern, converter: converter) {
                    shadows.insert(name)
                }
            }
            return
        }
        if case .stmt(let stmt) = item.item, let guardStmt = stmt.as(GuardStmtSyntax.self) {
            collectConditionShadows(guardStmt.conditions, converter: converter, into: &shadows)
        }
    }

    static func scopedShadows(
        for node: Syntax,
        converter: SourceLocationConverter
    ) -> Set<String> {
        var shadows: Set<String> = []
        if let ifExpr = node.as(IfExprSyntax.self) {
            collectConditionShadows(ifExpr.conditions, converter: converter, into: &shadows)
        } else if let whileStmt = node.as(WhileStmtSyntax.self) {
            collectConditionShadows(whileStmt.conditions, converter: converter, into: &shadows)
        } else if let forStmt = node.as(ForStmtSyntax.self) {
            for (name, _) in PatternNameExtractor.names(from: forStmt.pattern, converter: converter) {
                shadows.insert(name)
            }
        } else if let switchCase = node.as(SwitchCaseSyntax.self) {
            collectSwitchCaseShadows(switchCase, converter: converter, into: &shadows)
        } else if let catchClause = node.as(CatchClauseSyntax.self) {
            collectCatchShadows(catchClause, converter: converter, into: &shadows)
        } else if let closure = node.as(ClosureExprSyntax.self) {
            collectClosureShadows(closure, into: &shadows)
        }
        return shadows
    }

    private static func collectConditionShadows(
        _ conditions: ConditionElementListSyntax,
        converter: SourceLocationConverter,
        into shadows: inout Set<String>
    ) {
        for element in conditions {
            switch element.condition {
            case .optionalBinding(let binding):
                for (name, _) in PatternNameExtractor.names(from: binding.pattern, converter: converter) {
                    shadows.insert(name)
                }
            case .matchingPattern(let matching):
                for (name, _) in PatternNameExtractor.names(from: matching.pattern, converter: converter) {
                    shadows.insert(name)
                }
            default:
                break
            }
        }
    }

    private static func collectSwitchCaseShadows(
        _ switchCase: SwitchCaseSyntax,
        converter: SourceLocationConverter,
        into shadows: inout Set<String>
    ) {
        guard case .case(let label) = switchCase.label else { return }
        for item in label.caseItems {
            for (name, _) in PatternNameExtractor.names(from: item.pattern, converter: converter) {
                shadows.insert(name)
            }
        }
    }

    private static func collectCatchShadows(
        _ clause: CatchClauseSyntax,
        converter: SourceLocationConverter,
        into shadows: inout Set<String>
    ) {
        if clause.catchItems.isEmpty {
            shadows.insert("error")
            return
        }
        for item in clause.catchItems {
            if let pattern = item.pattern {
                for (name, _) in PatternNameExtractor.names(from: pattern, converter: converter) {
                    shadows.insert(name)
                }
            } else {
                shadows.insert("error")
            }
        }
    }

    private static func collectClosureShadows(
        _ closure: ClosureExprSyntax,
        into shadows: inout Set<String>
    ) {
        if let capture = closure.signature?.capture {
            collectClosureCaptures(capture, into: &shadows)
        }
        if let clause = closure.signature?.parameterClause {
            collectClosureParams(clause, into: &shadows)
        }
    }

    private static func collectClosureCaptures(
        _ capture: ClosureCaptureClauseSyntax,
        into shadows: inout Set<String>
    ) {
        for item in capture.items {
            if let alias = item.name?.text {
                shadows.insert(SyntaxHelpers.normalizedIdentifier(alias))
            } else if let ref = item.expression.as(DeclReferenceExprSyntax.self) {
                shadows.insert(SyntaxHelpers.normalizedIdentifier(ref.baseName.text))
            }
        }
    }

    private static func collectClosureParams(
        _ clause: ClosureSignatureSyntax.ParameterClause,
        into shadows: inout Set<String>
    ) {
        switch clause {
        case .simpleInput(let shorthand):
            for param in shorthand {
                shadows.insert(SyntaxHelpers.normalizedIdentifier(param.name.text))
            }
        case .parameterClause(let full):
            for param in full.parameters {
                let raw = (param.secondName ?? param.firstName).text
                shadows.insert(SyntaxHelpers.normalizedIdentifier(raw))
            }
        }
    }
}
