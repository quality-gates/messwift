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
                let accessorShadows = enclosingShadows.union(
                    NestedShadowCollector.accessorParameterShadows(for: accessor)
                )
                extract(
                    from: accessor.body?.statements,
                    enclosingOwnerKey: enclosingOwnerKey,
                    enclosingShadows: accessorShadows,
                    context: context,
                    accumulator: &accumulator
                )
            }
        }
    }

    private static func walkBlock(
        _ statements: CodeBlockItemListSyntax,
        enclosingOwnerKey: TypeKey?,
        inheritedBlockRange: Range<Int>? = nil,
        enclosingShadows: Set<String>,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        let blockRange = resolveBlockRange(for: statements, inherited: inheritedBlockRange)
        var shadows = enclosingShadows.union(hoistedFunctionShadows(in: statements))
        for item in statements {
            if case .decl(let decl) = item.item, let variable = decl.as(VariableDeclSyntax.self) {
                walkVariableDecl(
                    variable,
                    enclosingOwnerKey: enclosingOwnerKey,
                    blockRange: blockRange,
                    shadows: &shadows,
                    context: context,
                    accumulator: &accumulator
                )
                continue
            }
            walk(
                Syntax(item),
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: blockRange,
                enclosingShadows: shadows,
                context: context,
                accumulator: &accumulator
            )
            if case .stmt(let stmt) = item.item, let guardStmt = stmt.as(GuardStmtSyntax.self) {
                NestedShadowCollector.collectGuardShadows(guardStmt, converter: context.converter, into: &shadows)
            }
        }
    }

    private static func resolveBlockRange(
        for statements: CodeBlockItemListSyntax,
        inherited: Range<Int>?
    ) -> Range<Int> {
        if let inherited, statements.parent?.is(IfConfigClauseSyntax.self) == true {
            return inherited
        }
        let blockStart = statements.positionAfterSkippingLeadingTrivia.utf8Offset
        let blockEnd = statements.endPositionBeforeTrailingTrivia.utf8Offset
        return blockStart..<max(blockStart, blockEnd)
    }

    private static func hoistedFunctionShadows(in statements: CodeBlockItemListSyntax) -> Set<String> {
        var names: Set<String> = []
        for item in statements {
            if case .decl(let decl) = item.item, let fn = decl.as(FunctionDeclSyntax.self) {
                names.insert(SyntaxHelpers.normalizedIdentifier(fn.name.text))
            }
        }
        return names
    }

    private static func walkVariableDecl(
        _ variable: VariableDeclSyntax,
        enclosingOwnerKey: TypeKey?,
        blockRange: Range<Int>,
        shadows: inout Set<String>,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        walk(
            Syntax(variable.attributes),
            enclosingOwnerKey: enclosingOwnerKey,
            enclosingBlockRange: blockRange,
            enclosingShadows: shadows,
            context: context,
            accumulator: &accumulator
        )
        for binding in variable.bindings {
            if let initializer = binding.initializer {
                walk(
                    Syntax(initializer),
                    enclosingOwnerKey: enclosingOwnerKey,
                    enclosingBlockRange: blockRange,
                    enclosingShadows: shadows,
                    context: context,
                    accumulator: &accumulator
                )
            }
            for (name, _) in PatternNameExtractor.names(from: binding.pattern, converter: context.converter) {
                shadows.insert(name)
            }
            if let accessorBlock = binding.accessorBlock {
                walk(
                    Syntax(accessorBlock),
                    enclosingOwnerKey: enclosingOwnerKey,
                    enclosingBlockRange: blockRange,
                    enclosingShadows: shadows,
                    context: context,
                    accumulator: &accumulator
                )
            }
        }
    }

    private static func walk(
        _ node: Syntax,
        enclosingOwnerKey: TypeKey?,
        enclosingBlockRange: Range<Int>,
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
            let start = decl.positionAfterSkippingLeadingTrivia.utf8Offset
            let end = decl.endPositionBeforeTrailingTrivia.utf8Offset
            let scopeID = "\(context.path)#local:\(start)"
            let localScope = LocalTypeScope(
                declarationRange: start..<max(start, end),
                enclosingBlockRange: enclosingBlockRange
            )
            TypeFragmentBuilder.build(
                header: header,
                localScopeID: scopeID,
                localTypeScope: localScope,
                context: context,
                accumulator: &accumulator
            )
            return
        }
        if walkControlNode(
            node,
            enclosingOwnerKey: enclosingOwnerKey,
            enclosingBlockRange: enclosingBlockRange,
            enclosingShadows: enclosingShadows,
            context: context,
            accumulator: &accumulator
        ) {
            return
        }
        let nextShadows = enclosingShadows.union(
            NestedShadowCollector.scopedShadows(for: node, converter: context.converter)
        )
        for child in node.children(viewMode: .sourceAccurate) {
            walk(
                child,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: enclosingBlockRange,
                enclosingShadows: nextShadows,
                context: context,
                accumulator: &accumulator
            )
        }
    }

    private static func walkControlNode(
        _ node: Syntax,
        enclosingOwnerKey: TypeKey?,
        enclosingBlockRange: Range<Int>,
        enclosingShadows: Set<String>,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) -> Bool {
        if let block = node.as(CodeBlockItemListSyntax.self) {
            walkBlock(
                block,
                enclosingOwnerKey: enclosingOwnerKey,
                inheritedBlockRange: enclosingBlockRange,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
            return true
        }
        if let ifExpr = node.as(IfExprSyntax.self) {
            walkIfExpr(
                ifExpr,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: enclosingBlockRange,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
            return true
        }
        if let guardStmt = node.as(GuardStmtSyntax.self) {
            var condShadows = enclosingShadows
            walkConditions(
                guardStmt.conditions,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: enclosingBlockRange,
                shadows: &condShadows,
                context: context,
                accumulator: &accumulator
            )
            walkBlock(
                guardStmt.body.statements,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
            return true
        }
        if let whileStmt = node.as(WhileStmtSyntax.self) {
            var condShadows = enclosingShadows
            walkConditions(
                whileStmt.conditions,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: enclosingBlockRange,
                shadows: &condShadows,
                context: context,
                accumulator: &accumulator
            )
            walkBlock(
                whileStmt.body.statements,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: condShadows,
                context: context,
                accumulator: &accumulator
            )
            return true
        }
        if let forStmt = node.as(ForStmtSyntax.self) {
            walkForStmt(
                forStmt,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: enclosingBlockRange,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
            return true
        }
        return false
    }

    private static func walkForStmt(
        _ forStmt: ForStmtSyntax,
        enclosingOwnerKey: TypeKey?,
        enclosingBlockRange: Range<Int>,
        enclosingShadows: Set<String>,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        walk(
            Syntax(forStmt.sequence),
            enclosingOwnerKey: enclosingOwnerKey,
            enclosingBlockRange: enclosingBlockRange,
            enclosingShadows: enclosingShadows,
            context: context,
            accumulator: &accumulator
        )
        var loopShadows = enclosingShadows
        for (name, _) in PatternNameExtractor.names(from: forStmt.pattern, converter: context.converter) {
            loopShadows.insert(name)
        }
        if let whereClause = forStmt.whereClause {
            walk(
                Syntax(whereClause),
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: enclosingBlockRange,
                enclosingShadows: loopShadows,
                context: context,
                accumulator: &accumulator
            )
        }
        walkBlock(
            forStmt.body.statements,
            enclosingOwnerKey: enclosingOwnerKey,
            enclosingShadows: loopShadows,
            context: context,
            accumulator: &accumulator
        )
    }

    private static func walkConditions(
        _ conditions: ConditionElementListSyntax,
        enclosingOwnerKey: TypeKey?,
        enclosingBlockRange: Range<Int>,
        shadows: inout Set<String>,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        for element in conditions {
            walk(
                Syntax(element),
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: enclosingBlockRange,
                enclosingShadows: shadows,
                context: context,
                accumulator: &accumulator
            )
            NestedShadowCollector.collectConditionElementShadows(
                element,
                converter: context.converter,
                into: &shadows
            )
        }
    }

    private static func walkIfExpr(
        _ ifExpr: IfExprSyntax,
        enclosingOwnerKey: TypeKey?,
        enclosingBlockRange: Range<Int>,
        enclosingShadows: Set<String>,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        var bodyShadows = enclosingShadows
        walkConditions(
            ifExpr.conditions,
            enclosingOwnerKey: enclosingOwnerKey,
            enclosingBlockRange: enclosingBlockRange,
            shadows: &bodyShadows,
            context: context,
            accumulator: &accumulator
        )
        walkBlock(
            ifExpr.body.statements,
            enclosingOwnerKey: enclosingOwnerKey,
            enclosingShadows: bodyShadows,
            context: context,
            accumulator: &accumulator
        )
        guard let elseBody = ifExpr.elseBody else { return }
        switch elseBody {
        case .codeBlock(let block):
            walkBlock(
                block.statements,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
        case .ifExpr(let elseIf):
            walkIfExpr(
                elseIf,
                enclosingOwnerKey: enclosingOwnerKey,
                enclosingBlockRange: enclosingBlockRange,
                enclosingShadows: enclosingShadows,
                context: context,
                accumulator: &accumulator
            )
        }
    }
}

private enum NestedShadowCollector {
    static func collectGuardShadows(
        _ guardStmt: GuardStmtSyntax,
        converter: SourceLocationConverter,
        into shadows: inout Set<String>
    ) {
        collectConditionShadows(guardStmt.conditions, converter: converter, into: &shadows)
    }

    static func accessorParameterShadows(for accessor: AccessorDeclSyntax) -> Set<String> {
        if let raw = accessor.parameters?.name.text {
            return raw == "_" ? [] : [SyntaxHelpers.normalizedIdentifier(raw)]
        }
        switch accessor.accessorSpecifier.tokenKind {
        case .keyword(.set), .keyword(.willSet):
            return ["newValue"]
        case .keyword(.didSet):
            return ["oldValue"]
        default:
            return []
        }
    }

    static func scopedShadows(
        for node: Syntax,
        converter: SourceLocationConverter
    ) -> Set<String> {
        var shadows: Set<String> = []
        if let accessor = node.as(AccessorDeclSyntax.self) {
            shadows.formUnion(accessorParameterShadows(for: accessor))
        } else if let switchCase = node.as(SwitchCaseSyntax.self) {
            collectSwitchCaseShadows(switchCase, converter: converter, into: &shadows)
        } else if let catchClause = node.as(CatchClauseSyntax.self) {
            collectCatchShadows(catchClause, converter: converter, into: &shadows)
        } else if let closure = node.as(ClosureExprSyntax.self) {
            collectClosureShadows(closure, into: &shadows)
        }
        return shadows
    }

    static func collectConditionShadows(
        _ conditions: ConditionElementListSyntax,
        converter: SourceLocationConverter,
        into shadows: inout Set<String>
    ) {
        for element in conditions {
            collectConditionElementShadows(element, converter: converter, into: &shadows)
        }
    }

    static func collectConditionElementShadows(
        _ element: ConditionElementSyntax,
        converter: SourceLocationConverter,
        into shadows: inout Set<String>
    ) {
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
            if let raw = item.name?.text {
                if raw != "_" {
                    shadows.insert(SyntaxHelpers.normalizedIdentifier(raw))
                }
            } else if let ref = item.expression.as(DeclReferenceExprSyntax.self) {
                let raw = ref.baseName.text
                if raw != "_" && raw != "self" {
                    shadows.insert(SyntaxHelpers.normalizedIdentifier(raw))
                }
            }
        }
    }

    private static func collectClosureParams(
        _ clause: ClosureSignatureSyntax.ParameterClause,
        into shadows: inout Set<String>
    ) {
        switch clause {
        case .simpleInput(let shorthand):
            for param in shorthand where param.name.text != "_" {
                shadows.insert(SyntaxHelpers.normalizedIdentifier(param.name.text))
            }
        case .parameterClause(let full):
            for param in full.parameters {
                let raw = (param.secondName ?? param.firstName).text
                if raw != "_" {
                    shadows.insert(SyntaxHelpers.normalizedIdentifier(raw))
                }
            }
        }
    }
}
