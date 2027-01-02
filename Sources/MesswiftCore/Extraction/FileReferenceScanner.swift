import SwiftSyntax

struct FileReferenceSummary {
    let targets: SyntaxTargets
    let runs: PostfixRuns
    var mutatedIdentifiers: Set<String> = []
    var mutatedQualifiedMembers: Set<String> = []
    var staticMutationSites: [StaticMutationSite] = []
    var referencedPropertyNames: Set<String> = []
    var typeQualifiedCalls: Set<String> = []
    var referencedMemberSites: [String: Set<CallSiteFact>] = [:]
    var typeQualifiedCallSites: [String: Set<CallSiteFact>] = [:]
}

struct ReceiverTypeBinding: Sendable, Hashable {
    let typeName: String
    let originOffset: Int
    var arrayElement: TypeSyntax? = nil
}

struct ScopeBindings {
    var types: [String: ReceiverTypeBinding] = [:]
    var names: Set<String> = []
    var aliases: [String: String] = [:]
    var localNames: Set<String> = []

    mutating func bind(_ name: String) {
        names.insert(name)
        localNames.insert(name)
    }
}

struct FileWalkScope {
    var factoryResults: [String: FactoryResult] = [:]
    var enclosingType: String?
    var enclosingDeclOffset: Int?
    var isInsideLocalType = false
    var insideCallableBody = false
    var insideStaticCallable = false
    var selfShadowed = false
    var localBindings = ScopeBindings()

    mutating func updateCallableContext(for node: Syntax) {
        if let modifiers = staticBearingModifiers(of: node) {
            if !insideCallableBody {
                insideStaticCallable = SyntaxHelpers.isStatic(modifiers)
            }
            if !node.is(VariableDeclSyntax.self) {
                insideCallableBody = true
            }
        } else if node.is(InitializerDeclSyntax.self) || node.is(DeinitializerDeclSyntax.self) {
            insideCallableBody = true
            insideStaticCallable = false
        } else if node.is(AccessorDeclSyntax.self)
            || node.is(AccessorBlockSyntax.self)
            || node.is(ClosureExprSyntax.self) {
            insideCallableBody = true
        }
    }

    private func staticBearingModifiers(of node: Syntax) -> DeclModifierListSyntax? {
        if let fn = node.as(FunctionDeclSyntax.self) { return fn.modifiers }
        if let sub = node.as(SubscriptDeclSyntax.self) { return sub.modifiers }
        if let variable = node.as(VariableDeclSyntax.self) { return variable.modifiers }
        return nil
    }
}

enum FileReferenceScanner {
    static func scan(tree: SourceFileSyntax, index: SourceIndex) -> FileReferenceSummary {
        var summary = FileReferenceSummary(targets: index.targets, runs: index.runs)
        guard !index.targets.references.offsets.isEmpty else { return summary }
        walk(Syntax(tree), scope: FileWalkScope(factoryResults: FileFactoryIndex.results(in: tree)), into: &summary)
        return summary
    }

    static func walk(
        _ node: Syntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        guard summary.targets.references.contains(in: node) else { return }
        if let member = node.as(MemberAccessExprSyntax.self) {
            _ = FileMemberWalker.walkMember(member, scope: scope, into: &summary)
            return
        }
        if let call = node.as(FunctionCallExprSyntax.self) {
            FileCallWalker.walk(call, scope: scope, into: &summary)
            return
        }
        if FileScopeWalker.walkScopedNode(node, scope: scope, into: &summary) {
            return
        }
        let nextScope = updatedScope(for: node, current: scope)
        if handlePureAssignment(node, scope: nextScope, into: &summary) {
            return
        }
        inspectNode(node, scope: nextScope, into: &summary)
        for child in node.children(viewMode: .sourceAccurate) where child.kind != .token {
            walk(child, scope: nextScope, into: &summary)
        }
    }

    private static func handlePureAssignment(
        _ node: Syntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) -> Bool {
        if let seq = node.as(SequenceExprSyntax.self) {
            let elements = Array(seq.elements)
            guard let eqIndex = elements.firstIndex(where: { $0.is(AssignmentExprSyntax.self) }) else {
                return false
            }
            FileMutationScanner.inspectMutation(node, scope: scope, into: &summary)
            for index in 0..<eqIndex {
                walkWriteTarget(Syntax(elements[index]), scope: scope, into: &summary)
            }
            for index in (eqIndex + 1)..<elements.count {
                walk(Syntax(elements[index]), scope: scope, into: &summary)
            }
            return true
        }
        if let infix = node.as(InfixOperatorExprSyntax.self), infix.operator.is(AssignmentExprSyntax.self) {
            FileMutationScanner.inspectMutation(node, scope: scope, into: &summary)
            walkWriteTarget(Syntax(infix.leftOperand), scope: scope, into: &summary)
            walk(Syntax(infix.rightOperand), scope: scope, into: &summary)
            return true
        }
        return false
    }

    private static func walkWriteTarget(
        _ node: Syntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        if let member = node.as(MemberAccessExprSyntax.self) {
            if let base = member.base {
                walk(Syntax(base), scope: scope, into: &summary)
            }
            return
        }
        if let tuple = node.as(TupleExprSyntax.self) {
            for elem in tuple.elements {
                walkWriteTarget(Syntax(elem.expression), scope: scope, into: &summary)
            }
            return
        }
        if let opt = node.as(OptionalChainingExprSyntax.self) {
            walkWriteTarget(Syntax(opt.expression), scope: scope, into: &summary)
            return
        }
        if let forced = node.as(ForceUnwrapExprSyntax.self) {
            walkWriteTarget(Syntax(forced.expression), scope: scope, into: &summary)
            return
        }
        walk(node, scope: scope, into: &summary)
    }

    private static func inspectNode(
        _ node: Syntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        if let keyPath = node.as(KeyPathExprSyntax.self) {
            let offset = keyPath.positionAfterSkippingLeadingTrivia.utf8Offset
            for (index, component) in keyPath.components.enumerated() {
                if case .property(let prop) = component.component {
                    let name = SyntaxHelpers.normalizedIdentifier(prop.declName.baseName.text)
                    summary.referencedPropertyNames.insert(name)
                    summary.referencedMemberSites[name, default: []].insert(
                        CallSiteFact(
                            offset: offset,
                            callSignature: nil,
                            receiverTypeName: index == 0 ? keyPath.root.flatMap(TypeAliasExtractor.namedType) : nil
                        )
                    )
                }
            }
            return
        }
        FileMutationScanner.inspectMutation(node, scope: scope, into: &summary)
    }

    private static func updatedScope(for node: Syntax, current: FileWalkScope) -> FileWalkScope {
        if let typeName = declaredTypeName(of: node) {
            let isNewLocal = current.insideCallableBody
            let qualified = (isNewLocal || current.enclosingType == nil)
                ? typeName
                : "\(current.enclosingType!).\(typeName)"
            let declOffset = node.positionAfterSkippingLeadingTrivia.utf8Offset
            return FileWalkScope(
                factoryResults: current.factoryResults,
                enclosingType: qualified,
                enclosingDeclOffset: declOffset,
                isInsideLocalType: isNewLocal || current.isInsideLocalType,
                insideCallableBody: false,
                insideStaticCallable: false,
                selfShadowed: false,
                localBindings: ScopeBindings()
            )
        }
        var next = current
        next.updateCallableContext(for: node)
        if !next.selfShadowed, SelfShadowScanner.nodeShadowsSelf(node) {
            next.selfShadowed = true
        }
        ReceiverOriginResolver.recordBodyBindings(for: node, into: &next.localBindings)
        return next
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

private enum FileScopeWalker {
    static func walkScopedNode(
        _ node: Syntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) -> Bool {
        if let block = node.as(CodeBlockItemListSyntax.self) {
            walkBlock(block, scope: scope, fileScope: node.parent?.is(SourceFileSyntax.self) == true, into: &summary)
            return true
        }
        if let ifExpr = node.as(IfExprSyntax.self) {
            walkIfExpr(ifExpr, scope: scope, into: &summary)
            return true
        }
        if let guardStmt = node.as(GuardStmtSyntax.self) {
            var condScope = scope
            walkConditions(guardStmt.conditions, scope: &condScope, into: &summary)
            walkBlock(guardStmt.body.statements, scope: scope, into: &summary)
            return true
        }
        if let whileStmt = node.as(WhileStmtSyntax.self) {
            var condScope = scope
            walkConditions(whileStmt.conditions, scope: &condScope, into: &summary)
            walkBlock(whileStmt.body.statements, scope: condScope, into: &summary)
            return true
        }
        return FileClauseScopeWalker.walkClauseOrLoopNode(node, scope: scope, into: &summary)
    }

    @discardableResult
    static func walkBlock(
        _ statements: CodeBlockItemListSyntax,
        scope: FileWalkScope,
        fileScope: Bool = false,
        into summary: inout FileReferenceSummary
    ) -> FileWalkScope {
        var current = scope
        applyBlockPrelude(for: statements, to: &current)
        for item in statements {
            if case .decl(let decl) = item.item {
                if let variable = decl.as(VariableDeclSyntax.self) {
                    walkVariableDecl(variable, scope: &current, fileScope: fileScope, into: &summary)
                    continue
                }
                if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
                    walkIfConfig(ifConfig, scope: &current, fileScope: fileScope, into: &summary)
                    continue
                }
            }
            FileReferenceScanner.walk(Syntax(item), scope: current, into: &summary)
            if case .stmt(let stmt) = item.item, let guardStmt = stmt.as(GuardStmtSyntax.self) {
                if SelfShadowScanner.conditionsBindEscapedSelf(guardStmt.conditions) {
                    current.selfShadowed = true
                }
                ReceiverOriginResolver.recordGuardBindings(guardStmt, into: &current)
            }
        }
        return current
    }

    private static func walkIfConfig(
        _ ifConfig: IfConfigDeclSyntax,
        scope: inout FileWalkScope,
        fileScope: Bool,
        into summary: inout FileReferenceSummary
    ) {
        let isExhaustive = ifConfig.clauses.contains { $0.poundKeyword.tokenKind == .poundElse }
        var branchScopes: [FileWalkScope] = []
        for clause in ifConfig.clauses {
            if case .statements(let clauseStatements) = clause.elements {
                branchScopes.append(walkBlock(clauseStatements, scope: scope, fileScope: fileScope, into: &summary))
            } else {
                FileReferenceScanner.walk(Syntax(clause), scope: scope, into: &summary)
                branchScopes.append(scope)
            }
        }
        guard isExhaustive, !branchScopes.isEmpty else { return }
        if branchScopes.allSatisfy(\.selfShadowed) {
            scope.selfShadowed = true
        }
        let ifOffset = ifConfig.positionAfterSkippingLeadingTrivia.utf8Offset
        PatternBindingTracker.mergeExhaustiveBindings(
            branchScopes: branchScopes.map(\.localBindings),
            ifOffset: ifOffset,
            into: &scope.localBindings
        )
    }

    private static func applyBlockPrelude(
        for statements: CodeBlockItemListSyntax,
        to scope: inout FileWalkScope
    ) {
        if hasEscapedSelfFunction(in: statements) {
            scope.selfShadowed = true
        }
        if scope.insideCallableBody {
            BlockLocalScopeHoister.apply(in: statements, into: &scope.localBindings)
        }
    }

    private static func hasEscapedSelfFunction(in statements: CodeBlockItemListSyntax) -> Bool {
        statements.contains { item in
            if case .decl(let decl) = item.item, let fn = decl.as(FunctionDeclSyntax.self) {
                return fn.name.text == "`self`"
            }
            return false
        }
    }

    private static func walkVariableDecl(
        _ variable: VariableDeclSyntax,
        scope: inout FileWalkScope,
        fileScope: Bool,
        into summary: inout FileReferenceSummary
    ) {
        FileReferenceScanner.walk(Syntax(variable.attributes), scope: scope, into: &summary)
        for binding in variable.bindings {
            if let initializer = binding.initializer {
                FileReferenceScanner.walk(Syntax(initializer), scope: scope, into: &summary)
            }
            if SelfShadowScanner.patternBindsEscapedSelf(binding.pattern) {
                scope.selfShadowed = true
            }
            let previousNames = fileScope ? scope.localBindings.localNames : nil
            ReceiverOriginResolver.recordBinding(
                from: binding.pattern,
                typeAnnotation: binding.typeAnnotation?.type,
                initializer: binding.initializer?.value,
                into: &scope
            )
            if let previousNames {
                scope.localBindings.localNames = previousNames
            }
            if let accessorBlock = binding.accessorBlock {
                var accessorScope = scope
                accessorScope.updateCallableContext(for: Syntax(variable))
                accessorScope.insideCallableBody = true
                FileReferenceScanner.walk(Syntax(accessorBlock), scope: accessorScope, into: &summary)
            }
        }
    }

    private static func walkConditions(
        _ conditions: ConditionElementListSyntax,
        scope: inout FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        for element in conditions {
            FileReferenceScanner.walk(Syntax(element), scope: scope, into: &summary)
            if SelfShadowScanner.conditionElementBindsEscapedSelf(element) {
                scope.selfShadowed = true
            }
            switch element.condition {
            case .optionalBinding(let binding):
                ReceiverOriginResolver.recordBinding(
                    from: binding.pattern,
                    typeAnnotation: binding.typeAnnotation?.type,
                    initializer: binding.initializer?.value,
                    preserveExistingOnShorthand: binding.initializer == nil,
                    into: &scope
                )
            case .matchingPattern(let matching):
                PatternBindingTracker.clearPatternBindings(from: matching.pattern, into: &scope.localBindings)
            default:
                break
            }
        }
    }

    private static func walkIfExpr(
        _ ifExpr: IfExprSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        var bodyScope = scope
        walkConditions(ifExpr.conditions, scope: &bodyScope, into: &summary)
        walkBlock(ifExpr.body.statements, scope: bodyScope, into: &summary)
        guard let elseBody = ifExpr.elseBody else { return }
        switch elseBody {
        case .codeBlock(let block):
            walkBlock(block.statements, scope: scope, into: &summary)
        case .ifExpr(let elseIf):
            walkIfExpr(elseIf, scope: scope, into: &summary)
        }
    }

    static func walkClosure(
        _ closure: ClosureExprSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        var bodyScope = scope
        if let capture = closure.signature?.capture {
            for item in capture.items {
                if item.name == nil, let ref = item.expression.as(DeclReferenceExprSyntax.self) {
                    bodyScope.localBindings.localNames.insert(SyntaxHelpers.normalizedIdentifier(ref.baseName.text))
                }
                FileReferenceScanner.walk(Syntax(item.expression), scope: scope, into: &summary)
            }
        }
        bodyScope.insideCallableBody = true
        if SelfShadowScanner.closureBindsEscapedSelf(closure) {
            bodyScope.selfShadowed = true
        }
        ReceiverOriginResolver.recordClosureBindings(
            from: closure,
            outerScope: scope,
            into: &bodyScope.localBindings
        )
        walkBlock(closure.statements, scope: bodyScope, into: &summary)
    }
}

private enum FileClauseScopeWalker {
    static func walkClauseOrLoopNode(
        _ node: Syntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) -> Bool {
        if let forStmt = node.as(ForStmtSyntax.self) {
            walkForStmt(forStmt, scope: scope, into: &summary)
            return true
        }
        if let switchCase = node.as(SwitchCaseSyntax.self) {
            walkSwitchCase(switchCase, scope: scope, into: &summary)
            return true
        }
        if let catchClause = node.as(CatchClauseSyntax.self) {
            walkCatchClause(catchClause, scope: scope, into: &summary)
            return true
        }
        if let closure = node.as(ClosureExprSyntax.self) {
            FileScopeWalker.walkClosure(closure, scope: scope, into: &summary)
            return true
        }
        return false
    }

    private static func walkForStmt(
        _ forStmt: ForStmtSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        FileReferenceScanner.walk(Syntax(forStmt.pattern), scope: scope, into: &summary)
        FileReferenceScanner.walk(Syntax(forStmt.sequence), scope: scope, into: &summary)
        var loopScope = scope
        if SelfShadowScanner.patternBindsEscapedSelf(forStmt.pattern) {
            loopScope.selfShadowed = true
        }
        ReceiverOriginResolver.recordBinding(
            from: forStmt.pattern,
            typeAnnotation: forStmt.typeAnnotation?.type ?? ReceiverTypeExtractor.bindingFromExpression(
                forStmt.sequence, offset: forStmt.position.utf8Offset, scope: scope
            )?.arrayElement,
            initializer: nil,
            into: &loopScope
        )
        if let whereClause = forStmt.whereClause {
            FileReferenceScanner.walk(Syntax(whereClause), scope: loopScope, into: &summary)
        }
        FileScopeWalker.walkBlock(forStmt.body.statements, scope: loopScope, into: &summary)
    }

    static func walkSwitchCase(
        _ switchCase: SwitchCaseSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        var caseScope = scope
        if case .case(let label) = switchCase.label {
            for item in label.caseItems {
                FileReferenceScanner.walk(Syntax(item.pattern), scope: scope, into: &summary)
                var itemScope = scope
                if SelfShadowScanner.patternBindsEscapedSelf(item.pattern) {
                    itemScope.selfShadowed = true
                    caseScope.selfShadowed = true
                }
                PatternBindingTracker.clearPatternBindings(from: item.pattern, into: &itemScope.localBindings)
                PatternBindingTracker.clearPatternBindings(from: item.pattern, into: &caseScope.localBindings)
                if let whereClause = item.whereClause {
                    FileReferenceScanner.walk(Syntax(whereClause), scope: itemScope, into: &summary)
                }
            }
        }
        FileScopeWalker.walkBlock(switchCase.statements, scope: caseScope, into: &summary)
    }

    static func walkCatchClause(
        _ catchClause: CatchClauseSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        var catchScope = scope
        if catchClause.catchItems.isEmpty {
            catchScope.localBindings.types.removeValue(forKey: "error")
            catchScope.localBindings.bind("error")
        }
        for item in catchClause.catchItems {
            var itemScope = scope
            if let pattern = item.pattern {
                FileReferenceScanner.walk(Syntax(pattern), scope: scope, into: &summary)
                if SelfShadowScanner.patternBindsEscapedSelf(pattern) {
                    itemScope.selfShadowed = true
                    catchScope.selfShadowed = true
                }
                PatternBindingTracker.clearPatternBindings(from: pattern, into: &itemScope.localBindings)
                PatternBindingTracker.clearPatternBindings(from: pattern, into: &catchScope.localBindings)
            } else {
                itemScope.localBindings.types.removeValue(forKey: "error")
                itemScope.localBindings.bind("error")
                catchScope.localBindings.types.removeValue(forKey: "error")
                catchScope.localBindings.bind("error")
            }
            if let whereClause = item.whereClause {
                FileReferenceScanner.walk(Syntax(whereClause), scope: itemScope, into: &summary)
            }
        }
        FileScopeWalker.walkBlock(catchClause.body.statements, scope: catchScope, into: &summary)
    }
}

private enum BlockLocalScopeHoister {
    static func apply(in statements: CodeBlockItemListSyntax, into bindings: inout ScopeBindings) {
        for item in statements {
            guard case .decl(let decl) = item.item else { continue }
            if let alias = decl.as(TypeAliasDeclSyntax.self),
               let target = TypeAliasExtractor.typeAliasTarget(from: alias.initializer.value) {
                let name = SyntaxHelpers.normalizedIdentifier(alias.name.text)
                bindings.aliases[name] = target
            } else if let (typeName, members) = nominalTypeInfo(of: decl) {
                bindings.names.remove(typeName)
                bindings.localNames.remove(typeName)
                bindings.types.removeValue(forKey: typeName)
                collectMemberAliases(members, prefix: typeName, into: &bindings.aliases)
            }
        }
    }

    private static func collectMemberAliases(
        _ members: MemberBlockItemListSyntax,
        prefix: String,
        into aliases: inout [String: String]
    ) {
        for item in members {
            let decl = item.decl
            if let alias = decl.as(TypeAliasDeclSyntax.self),
               let rawTarget = TypeAliasExtractor.typeAliasTarget(from: alias.initializer.value) {
                let name = SyntaxHelpers.normalizedIdentifier(alias.name.text)
                let target = TypeAliasPathResolver.qualifySelfTarget(rawTarget, ownerType: prefix)
                aliases["\(prefix).\(name)"] = target
            } else if let (nestedName, nestedMembers) = nominalTypeInfo(of: decl) {
                collectMemberAliases(nestedMembers, prefix: "\(prefix).\(nestedName)", into: &aliases)
            }
        }
    }

    private static func nominalTypeInfo(of decl: DeclSyntax) -> (String, MemberBlockItemListSyntax)? {
        if let cls = decl.as(ClassDeclSyntax.self) {
            return (SyntaxHelpers.normalizedIdentifier(cls.name.text), cls.memberBlock.members)
        }
        if let str = decl.as(StructDeclSyntax.self) {
            return (SyntaxHelpers.normalizedIdentifier(str.name.text), str.memberBlock.members)
        }
        if let enm = decl.as(EnumDeclSyntax.self) {
            return (SyntaxHelpers.normalizedIdentifier(enm.name.text), enm.memberBlock.members)
        }
        if let act = decl.as(ActorDeclSyntax.self) {
            return (SyntaxHelpers.normalizedIdentifier(act.name.text), act.memberBlock.members)
        }
        return nil
    }
}

enum ReceiverTypeExtractor {
    static func fieldType(_ binding: PatternBindingSyntax) -> String? {
        if let type = binding.typeAnnotation?.type { return typeName(from: type) }
        guard let value = binding.initializer?.value,
              let call = ReceiverOriginResolver.unwrapReceiver(value).as(FunctionCallExprSyntax.self) else { return nil }
        return constructedTypePrefix(of: call.calledExpression)
    }

    static func typeName(from type: TypeSyntax, aliases: [String: String] = [:]) -> String? {
        if type.is(ArrayTypeSyntax.self) { return "Array" }
        if type.is(DictionaryTypeSyntax.self) { return "Dictionary" }
        guard let raw = TypeAliasExtractor.namedType(from: type) else { return nil }
        return resolveLocalAlias(raw, aliases: aliases)
    }

    static func resolveLocalAlias(_ name: String, aliases: [String: String]) -> String {
        guard !aliases.isEmpty else { return name }
        return TypeAliasPathResolver.resolve(name, ownerType: nil, aliases: aliases)
    }

    static func bindingFromExpression(
        _ expr: ExprSyntax,
        offset: Int,
        scope: FileWalkScope
    ) -> ReceiverTypeBinding? {
        let unwrapped = ReceiverOriginResolver.unwrapReceiver(expr)
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            return scope.localBindings.types[SyntaxHelpers.normalizedIdentifier(ref.baseName.text)]
        }
        if let call = unwrapped.as(FunctionCallExprSyntax.self),
           let prefix = constructedTypePrefix(of: call.calledExpression) {
            let resolved = resolveLocalAlias(prefix, aliases: scope.localBindings.aliases)
            return ReceiverTypeBinding(typeName: resolved, originOffset: offset)
        }
        if let call = unwrapped.as(FunctionCallExprSyntax.self),
           let ref = call.calledExpression.as(DeclReferenceExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
            if !scope.localBindings.names.contains(name) { return scope.factoryResults[name]?.match(call) }
        }
        if let castName = castTargetTypeName(of: unwrapped, aliases: scope.localBindings.aliases) {
            return ReceiverTypeBinding(typeName: castName, originOffset: offset)
        }
        if let builtin = primitiveLiteralType(of: unwrapped) ?? ArithmeticTypeInferrer.typeName(of: unwrapped, scope: scope) {
            return ReceiverTypeBinding(typeName: builtin, originOffset: offset)
        }
        return nil
    }

    private static let literalTypesBySyntax: [SyntaxKind: String] = [
        .integerLiteralExpr: "Int",
        .floatLiteralExpr: "Double",
        .stringLiteralExpr: "String",
        .booleanLiteralExpr: "Bool",
    ]

    fileprivate static func primitiveLiteralType(of expr: ExprSyntax) -> String? {
        if let direct = literalTypesBySyntax[expr.kind] {
            return direct
        }
        guard let prefix = expr.as(PrefixOperatorExprSyntax.self),
              prefix.operator.text == "-" || prefix.operator.text == "+" else {
            return nil
        }
        let operand = ExprUnwrapper.unwrapParentheses(prefix.expression)
        let kind = operand.kind
        return (kind == .integerLiteralExpr || kind == .floatLiteralExpr) ? literalTypesBySyntax[kind] : nil
    }

    private static func constructedTypePrefix(of expr: ExprSyntax) -> String? {
        let unwrapped = ExprUnwrapper.unwrapParentheses(expr)
        if let prefix = CallReferenceScanner.qualifiedTypePrefix(of: unwrapped) {
            return prefix
        }
        if let member = unwrapped.as(MemberAccessExprSyntax.self),
           SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text) == "init",
           let base = member.base {
            return CallReferenceScanner.qualifiedTypePrefix(of: base)
        }
        return nil
    }

    private static func castTargetTypeName(of expr: ExprSyntax, aliases: [String: String]) -> String? {
        if let asExpr = expr.as(AsExprSyntax.self) {
            return typeName(from: asExpr.type, aliases: aliases)
        }
        if let seq = expr.as(SequenceExprSyntax.self) {
            let elements = Array(seq.elements)
            if elements.count >= 2,
               elements[elements.count - 2].is(UnresolvedAsExprSyntax.self),
               let typeExpr = elements.last?.as(TypeExprSyntax.self) {
                return typeName(from: typeExpr.type, aliases: aliases)
            }
        }
        return nil
    }
}

private enum ArithmeticTypeInferrer {
    private static let operators: Set<String> = ["+", "-", "*", "/", "%"]

    static func typeName(of expr: ExprSyntax, scope: FileWalkScope) -> String? {
        guard let sequence = expr.as(SequenceExprSyntax.self) else { return nil }
        var literalTypes: Set<String> = []
        var operandTypes: Set<String> = []
        for (index, element) in sequence.elements.enumerated() {
            if index.isMultiple(of: 2) {
                let operand = ExprUnwrapper.unwrapParentheses(element)
                if let literal = ReceiverTypeExtractor.primitiveLiteralType(of: operand) {
                    literalTypes.insert(literal)
                } else if let type = operandType(of: operand, scope: scope) {
                    operandTypes.insert(type)
                } else {
                    return nil
                }
            } else if !isArithmeticOperator(element) {
                return nil
            }
        }
        return commonType(literals: literalTypes, operands: operandTypes)
    }

    private static func isArithmeticOperator(_ expr: ExprSyntax) -> Bool {
        guard let binary = expr.as(BinaryOperatorExprSyntax.self) else { return false }
        return operators.contains(binary.operator.text)
    }

    private static func operandType(of expr: ExprSyntax, scope: FileWalkScope) -> String? {
        let binding = ReceiverTypeExtractor.bindingFromExpression(expr, offset: 0, scope: scope)
        return binding.map(\.typeName).flatMap { TypeAliasPathResolver.isKnownBuiltinType($0) ? $0 : nil }
    }

    private static func commonType(literals: Set<String>, operands: Set<String>) -> String? {
        if let only = operands.first {
            return operands.count == 1 ? only : nil
        }
        return literals == ["Int", "Double"] ? "Double" : (literals.count == 1 ? literals.first : nil)
    }
}

private enum PatternBindingTracker {
    static func mergeExhaustiveBindings(
        branchScopes: [ScopeBindings],
        ifOffset: Int,
        into bindings: inout ScopeBindings
    ) {
        guard let firstBranch = branchScopes.first else { return }
        var commonNames = firstBranch.names
        var commonLocals = firstBranch.localNames
        var affectedNames = Set(bindings.types.keys)
        for branch in branchScopes {
            commonNames.formIntersection(branch.names)
            commonLocals.formIntersection(branch.localNames)
            affectedNames.formUnion(branch.types.keys)
        }
        bindings.names.formUnion(commonNames)
        bindings.localNames.formUnion(commonLocals)
        for name in affectedNames {
            let branchValues = branchScopes.map { $0.types[name] }
            guard branchValues.allSatisfy({ $0 != nil }) else {
                bindings.types.removeValue(forKey: name)
                continue
            }
            let typeNames = Set(branchValues.compactMap { $0?.typeName })
            if typeNames.count == 1, let commonType = typeNames.first {
                let earliest = branchValues.compactMap { $0?.originOffset }.min() ?? ifOffset
                bindings.types[name] = ReceiverTypeBinding(typeName: commonType, originOffset: earliest)
            } else {
                bindings.types.removeValue(forKey: name)
            }
        }
    }

    static func recordParameterClause(
        _ clause: FunctionParameterClauseSyntax,
        into bindings: inout ScopeBindings
    ) {
        for param in clause.parameters {
            recordTypedToken(param.secondName ?? param.firstName, type: param.type, into: &bindings)
        }
    }

    static func recordTypedToken(
        _ token: TokenSyntax,
        type: TypeSyntax?,
        into bindings: inout ScopeBindings
    ) {
        let raw = token.text
        guard raw != "_" else { return }
        let name = SyntaxHelpers.normalizedIdentifier(raw)
        bindings.bind(name)
        if let type, let resolvedName = ReceiverTypeExtractor.typeName(from: type, aliases: bindings.aliases) {
            let offset = token.positionAfterSkippingLeadingTrivia.utf8Offset
            bindings.types[name] = ReceiverTypeBinding(
                typeName: resolvedName, originOffset: offset, arrayElement: type.as(ArrayTypeSyntax.self)?.element
            )
        } else {
            bindings.types.removeValue(forKey: name)
        }
    }

    static func clearPatternBindings(
        from pattern: PatternSyntax,
        into bindings: inout ScopeBindings
    ) {
        applyBinding(nil, to: pattern, preserveExisting: false, into: &bindings)
    }

    static func applyBinding(
        _ resolved: ReceiverTypeBinding?,
        to pattern: PatternSyntax,
        preserveExisting: Bool,
        into bindings: inout ScopeBindings
    ) {
        if let ident = pattern.as(IdentifierPatternSyntax.self) {
            applyIdentifierBinding(
                resolved,
                ident: ident,
                preserveExisting: preserveExisting,
                into: &bindings
            )
            return
        }
        if let tuple = pattern.as(TuplePatternSyntax.self) {
            for element in tuple.elements {
                applyBinding(nil, to: element.pattern, preserveExisting: false, into: &bindings)
            }
            return
        }
        if let valueBinding = pattern.as(ValueBindingPatternSyntax.self) {
            applyBinding(resolved, to: valueBinding.pattern, preserveExisting: preserveExisting, into: &bindings)
        } else if let exprPattern = pattern.as(ExpressionPatternSyntax.self) {
            clearNestedPatterns(in: Syntax(exprPattern.expression), into: &bindings)
        }
    }

    private static func applyIdentifierBinding(
        _ resolved: ReceiverTypeBinding?,
        ident: IdentifierPatternSyntax,
        preserveExisting: Bool,
        into bindings: inout ScopeBindings
    ) {
        let raw = ident.identifier.text
        guard raw != "_" else { return }
        let name = SyntaxHelpers.normalizedIdentifier(raw)
        bindings.bind(name)
        if preserveExisting, bindings.types[name] != nil {
            return
        }
        if let resolved {
            bindings.types[name] = resolved
        } else {
            bindings.types.removeValue(forKey: name)
        }
    }

    private static func clearNestedPatterns(
        in node: Syntax,
        into bindings: inout ScopeBindings
    ) {
        if node.is(ClosureExprSyntax.self) { return }
        if let patternExpr = node.as(PatternExprSyntax.self) {
            applyBinding(nil, to: patternExpr.pattern, preserveExisting: false, into: &bindings)
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            clearNestedPatterns(in: child, into: &bindings)
        }
    }
}

private enum ReceiverOriginResolver {
    static func resolveReceiver(
        for base: ExprSyntax?,
        offset: Int,
        scope: FileWalkScope
    ) -> ReceiverTypeBinding? {
        guard let base else { return nil }
        return ReceiverTypeExtractor.bindingFromExpression(base, offset: offset, scope: scope)
    }

    static func unwrapReceiver(_ expr: ExprSyntax) -> ExprSyntax {
        var current = ExprUnwrapper.unwrapParentheses(expr)
        while let next = unwrapReceiverOnce(current) {
            current = ExprUnwrapper.unwrapParentheses(next)
        }
        return current
    }

    private static func unwrapReceiverOnce(_ expr: ExprSyntax) -> ExprSyntax? {
        if let opt = expr.as(OptionalChainingExprSyntax.self) { return opt.expression }
        if let forced = expr.as(ForceUnwrapExprSyntax.self) { return forced.expression }
        if let tryExpr = expr.as(TryExprSyntax.self) { return tryExpr.expression }
        if let awaitExpr = expr.as(AwaitExprSyntax.self) { return awaitExpr.expression }
        return nil
    }

    static func recordBinding(
        from pattern: PatternSyntax,
        typeAnnotation: TypeSyntax?,
        initializer: ExprSyntax?,
        preserveExistingOnShorthand: Bool = false,
        into scope: inout FileWalkScope
    ) {
        let offset = pattern.positionAfterSkippingLeadingTrivia.utf8Offset
        let resolved: ReceiverTypeBinding?
        if let typeAnnotation,
           let resolvedName = ReceiverTypeExtractor.typeName(
               from: typeAnnotation,
               aliases: scope.localBindings.aliases
           ) {
            resolved = ReceiverTypeBinding(
                typeName: resolvedName, originOffset: typeAnnotation.positionAfterSkippingLeadingTrivia.utf8Offset,
                arrayElement: typeAnnotation.as(ArrayTypeSyntax.self)?.element
            )
        } else if let initializer {
            resolved = ReceiverTypeExtractor.bindingFromExpression(initializer, offset: offset, scope: scope)
        } else {
            resolved = nil
        }
        PatternBindingTracker.applyBinding(
            resolved,
            to: pattern,
            preserveExisting: preserveExistingOnShorthand,
            into: &scope.localBindings
        )
    }

    static func recordGuardBindings(
        _ guardStmt: GuardStmtSyntax,
        into scope: inout FileWalkScope
    ) {
        for element in guardStmt.conditions {
            switch element.condition {
            case .optionalBinding(let binding):
                recordBinding(
                    from: binding.pattern,
                    typeAnnotation: binding.typeAnnotation?.type,
                    initializer: binding.initializer?.value,
                    preserveExistingOnShorthand: binding.initializer == nil,
                    into: &scope
                )
            case .matchingPattern(let matching):
                PatternBindingTracker.clearPatternBindings(from: matching.pattern, into: &scope.localBindings)
            default:
                break
            }
        }
    }

    static func recordBodyBindings(
        for body: Syntax,
        into bindings: inout ScopeBindings
    ) {
        guard body.is(CodeBlockSyntax.self) || body.is(AccessorBlockSyntax.self), let node = body.parent else { return }
        if let fn = node.as(FunctionDeclSyntax.self) {
            PatternBindingTracker.recordParameterClause(fn.signature.parameterClause, into: &bindings)
        } else if let initDecl = node.as(InitializerDeclSyntax.self) {
            PatternBindingTracker.recordParameterClause(initDecl.signature.parameterClause, into: &bindings)
        } else if let sub = node.as(SubscriptDeclSyntax.self) {
            PatternBindingTracker.recordParameterClause(sub.parameterClause, into: &bindings)
        } else if let accessor = node.as(AccessorDeclSyntax.self) {
            for name in accessor.parameterShadows {
                bindings.bind(name)
                bindings.types.removeValue(forKey: name)
            }
        }
    }

    static func recordClosureBindings(
        from closure: ClosureExprSyntax,
        outerScope: FileWalkScope,
        into bindings: inout ScopeBindings
    ) {
        if let capture = closure.signature?.capture {
            recordCaptureBindings(capture, outerScope: outerScope, into: &bindings)
        }
        guard let clause = closure.signature?.parameterClause else { return }
        switch clause {
        case .simpleInput(let shorthand):
            let annotation = closure.parent?.parent?.as(PatternBindingSyntax.self)?.typeAnnotation
            let params = annotation?.type.as(FunctionTypeSyntax.self)?.parameters.map(\.type) ?? []
            for (index, param) in shorthand.enumerated() {
                let type = params.count == shorthand.count ? params[index] : nil
                PatternBindingTracker.recordTypedToken(param.name, type: type, into: &bindings)
            }
        case .parameterClause(let full):
            for param in full.parameters {
                PatternBindingTracker.recordTypedToken(
                    param.secondName ?? param.firstName,
                    type: param.type,
                    into: &bindings
                )
            }
        }
    }

    private static func recordCaptureBindings(
        _ capture: ClosureCaptureClauseSyntax,
        outerScope: FileWalkScope,
        into bindings: inout ScopeBindings
    ) {
        for item in capture.items {
            guard let nameToken = item.name else { continue }
            let raw = nameToken.text
            guard raw != "_" else { continue }
            let name = SyntaxHelpers.normalizedIdentifier(raw)
            bindings.bind(name)
            let offset = nameToken.positionAfterSkippingLeadingTrivia.utf8Offset
            if let resolved = ReceiverTypeExtractor.bindingFromExpression(
                item.expression,
                offset: offset,
                scope: outerScope
            ) {
                bindings.types[name] = resolved
            } else {
                bindings.types.removeValue(forKey: name)
            }
        }
    }
}

private enum CallDispatchResolver {
    static func receiverHint(_ base: ExprSyntax?, scope: FileWalkScope) -> ReceiverHint? {
        guard let expression = base else { return .implicitMember }
        let base = ReceiverOriginResolver.unwrapReceiver(expression)
        guard let owner = scope.enclosingType else { return nil }
        if let ref = base.as(DeclReferenceExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
            return scope.localBindings.names.contains(name) ? nil : .field(owner: owner, name: name)
        }
        if let member = base.as(MemberAccessExprSyntax.self),
           CallDispatchResolver.isUnshadowedSelfBase(member.base, scope: scope) {
            return .field(owner: owner, name: SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text))
        }
        return nil
    }

    static func isUnshadowedSelfBase(_ base: ExprSyntax?, scope: FileWalkScope) -> Bool {
        guard let base, !scope.selfShadowed else { return false }
        return ReceiverOriginResolver.unwrapReceiver(base).as(DeclReferenceExprSyntax.self)?.baseName.text == "self"
    }

    static func resolveSelfQualification(_ prefix: String, scope: FileWalkScope) -> String {
        guard let enclosing = scope.enclosingType else { return prefix }
        if prefix == "Self" {
            return enclosing
        }
        if prefix.hasPrefix("Self.") {
            return "\(enclosing).\(prefix.dropFirst(5))"
        }
        return prefix
    }

    static func referenceDispatch(
        typeQualification: TypeQualification?,
        isUnshadowedSelf: Bool,
        scope: FileWalkScope
    ) -> CallDispatchKind {
        if typeQualification != nil { return .any }
        if isUnshadowedSelf { return scope.insideStaticCallable ? .staticOnly : .instance }
        return .instance
    }

    static func callDispatchKind(
        typeQualification: TypeQualification?,
        isUnshadowedSelf: Bool,
        hasExplicitLabels: Bool,
        hasSingleUnlabeledArg: Bool,
        hasCurriedOuter: Bool,
        scope: FileWalkScope
    ) -> CallDispatchKind {
        if typeQualification != nil {
            return (hasExplicitLabels && hasSingleUnlabeledArg && !hasCurriedOuter) ? .any : .staticOnly
        }
        if isUnshadowedSelf { return scope.insideStaticCallable ? .staticOnly : .instance }
        return .instance
    }

    static func resolveSingleArgType(
        _ arg: ExprSyntax?,
        offset: Int,
        scope: FileWalkScope
    ) -> String? {
        guard let arg else { return nil }
        if isUnshadowedSelfBase(arg, scope: scope) {
            return scope.enclosingType
        }
        return ReceiverOriginResolver.resolveReceiver(for: arg, offset: offset, scope: scope)?.typeName
    }

    static func isPartialInstanceApplication(
        typeQualification: TypeQualification?,
        hasExplicitLabels: Bool,
        hasCurriedOuter: Bool,
        singleUnlabeledArg: ExprSyntax?
    ) -> Bool {
        guard typeQualification != nil,
              !hasExplicitLabels,
              !hasCurriedOuter,
              let arg = singleUnlabeledArg else {
            return false
        }
        return ExprUnwrapper.curriedLiteralKind(for: arg) == nil
    }
}

private enum CallReferenceScanner {
    static func directCallSite(
        for member: MemberAccessExprSyntax,
        typeQualification: TypeQualification?,
        scope: FileWalkScope
    ) -> CallSiteFact {
        let offset = member.declName.positionAfterSkippingLeadingTrivia.utf8Offset
        let isUnshadowedSelf = CallDispatchResolver.isUnshadowedSelfBase(member.base, scope: scope)
        let explicitLabels = CallArgumentExtractor.explicitDeclLabels(from: member.declName.argumentNames)
        let receiverBinding: ReceiverTypeBinding?
        if typeQualification != nil {
            receiverBinding = nil
        } else if isUnshadowedSelf, let enclosing = scope.enclosingType {
            receiverBinding = ReceiverTypeBinding(typeName: enclosing, originOffset: offset)
        } else {
            receiverBinding = ReceiverOriginResolver.resolveReceiver(for: member.base, offset: offset, scope: scope)
        }
        guard let innerCall = enclosingDirectCall(of: Syntax(member)) else {
            let refDispatch = CallDispatchResolver.referenceDispatch(
                typeQualification: typeQualification,
                isUnshadowedSelf: isUnshadowedSelf,
                scope: scope
            )
            let refSignature = explicitLabels.map {
                CallSignature(labels: $0, dispatch: refDispatch, exactMatch: true)
            }
            return CallSiteFact(
                offset: offset,
                callSignature: refSignature,
                curriedSignature: nil,
                literalCurriedKind: nil,
                typeQualification: typeQualification,
                receiverTypeName: receiverBinding?.typeName,
                receiverOriginOffset: receiverBinding?.originOffset,
                receiverHint: CallDispatchResolver.receiverHint(member.base, scope: scope)
            )
        }
        let singleArg = CallArgumentExtractor.singleUnlabeledArgument(of: innerCall)
        let curried = typeQualification != nil
            ? enclosingCurriedCallInfo(for: innerCall, explicitLabels: explicitLabels)
            : nil
        let argTypeName = typeQualification != nil
            ? CallDispatchResolver.resolveSingleArgType(singleArg, offset: offset, scope: scope)
            : nil
        let callDispatch = CallDispatchResolver.callDispatchKind(
            typeQualification: typeQualification,
            isUnshadowedSelf: isUnshadowedSelf,
            hasExplicitLabels: explicitLabels != nil,
            hasSingleUnlabeledArg: singleArg != nil,
            hasCurriedOuter: curried != nil,
            scope: scope
        )
        let signature = buildCallSignature(
            innerCall: innerCall,
            explicitLabels: explicitLabels,
            dispatch: callDispatch,
            singleArgTypeName: argTypeName
        )
        let isPartial = CallDispatchResolver.isPartialInstanceApplication(
            typeQualification: typeQualification,
            hasExplicitLabels: explicitLabels != nil,
            hasCurriedOuter: curried != nil,
            singleUnlabeledArg: singleArg
        )
        return CallSiteFact(
            offset: offset,
            callSignature: signature,
            curriedSignature: curried?.signature,
            literalCurriedKind: curried?.literalKind,
            typeQualification: typeQualification,
            receiverTypeName: typeQualification != nil ? argTypeName : receiverBinding?.typeName,
            receiverOriginOffset: receiverBinding?.originOffset,
            receiverHint: CallDispatchResolver.receiverHint(member.base, scope: scope),
            isPartialInstanceApp: isPartial
        )
    }

    private static func buildCallSignature(
        innerCall: FunctionCallExprSyntax,
        explicitLabels: [CallArgumentLabel]?,
        dispatch: CallDispatchKind,
        singleArgTypeName: String?
    ) -> CallSignature {
        if let explicitLabels {
            return CallSignature(
                labels: explicitLabels,
                dispatch: dispatch,
                exactMatch: true,
                singleArgTypeName: singleArgTypeName
            )
        }
        let raw = CallArgumentExtractor.signature(of: innerCall, dispatch: dispatch)
        return CallSignature(
            labels: raw.labels,
            dispatch: raw.dispatch,
            exactMatch: raw.exactMatch,
            singleArgTypeName: singleArgTypeName
        )
    }

    static func enclosingDirectCall(of node: Syntax) -> FunctionCallExprSyntax? {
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

    private static func enclosingCurriedCallInfo(
        for innerCall: FunctionCallExprSyntax,
        explicitLabels: [CallArgumentLabel]? = nil
    ) -> (signature: CallSignature, literalKind: CurriedLiteralKind?)? {
        guard let receiver = CallArgumentExtractor.singleUnlabeledArgument(of: innerCall),
              let outerCall = enclosingDirectCall(of: Syntax(innerCall)) else {
            return nil
        }
        let outerSignature = CallArgumentExtractor.signature(of: outerCall, dispatch: .instance)
        let effective = explicitLabels.map {
            CallSignature(labels: $0, dispatch: .instance, exactMatch: true)
        } ?? outerSignature
        return (
            signature: effective,
            literalKind: ExprUnwrapper.curriedLiteralKind(for: receiver)
        )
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
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        guard let member = ExprUnwrapper.unwrapParentheses(call.calledExpression).as(MemberAccessExprSyntax.self),
              let base = member.base,
              let rawPrefix = qualifiedTypePrefix(of: base) else {
            return
        }
        let typePrefix = CallDispatchResolver.resolveSelfQualification(rawPrefix, scope: scope)
        let memberName = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        let qualified = "\(typePrefix).\(memberName)"
        let offset = member.declName.positionAfterSkippingLeadingTrivia.utf8Offset
        let explicitLabels = CallArgumentExtractor.explicitDeclLabels(from: member.declName.argumentNames)
        let singleArg = CallArgumentExtractor.singleUnlabeledArgument(of: call)
        let curried = enclosingCurriedCallInfo(for: call, explicitLabels: explicitLabels)
        let argTypeName = CallDispatchResolver.resolveSingleArgType(singleArg, offset: offset, scope: scope)
        let dispatch: CallDispatchKind = (explicitLabels != nil && singleArg != nil && curried == nil)
            ? .any
            : .staticOnly
        let signature = buildCallSignature(
            innerCall: call,
            explicitLabels: explicitLabels,
            dispatch: dispatch,
            singleArgTypeName: argTypeName
        )
        let isPartial = CallDispatchResolver.isPartialInstanceApplication(
            typeQualification: .root(typePrefix),
            hasExplicitLabels: explicitLabels != nil,
            hasCurriedOuter: curried != nil,
            singleUnlabeledArg: singleArg
        )
        summary.typeQualifiedCalls.insert(qualified)
        summary.typeQualifiedCallSites[qualified, default: []].insert(
            CallSiteFact(
                offset: offset,
                callSignature: signature,
                curriedSignature: curried?.signature,
                literalCurriedKind: curried?.literalKind,
                typeQualification: .root(typePrefix),
                receiverTypeName: argTypeName,
                isPartialInstanceApp: isPartial
            )
        )
    }

    static func qualifiedTypePrefix(of expr: ExprSyntax) -> String? {
        let unwrapped = ExprUnwrapper.unwrapTypeExpr(expr)
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
            guard let first = name.first, first.isUppercase else { return nil }
            return name
        }
        guard let member = unwrapped.as(MemberAccessExprSyntax.self), let base = member.base else {
            return nil
        }
        let leaf = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        guard let first = leaf.first, first.isUppercase, let parent = qualifiedTypePrefix(of: base) else {
            return nil
        }
        return "\(parent).\(leaf)"
    }
}

private enum SelfShadowScanner {
    static func nodeShadowsSelf(_ node: Syntax) -> Bool {
        if let fn = node.as(FunctionDeclSyntax.self) {
            return parametersBindEscapedSelf(fn.signature.parameterClause)
        }
        if let initDecl = node.as(InitializerDeclSyntax.self) {
            return parametersBindEscapedSelf(initDecl.signature.parameterClause)
        }
        if let sub = node.as(SubscriptDeclSyntax.self) {
            return parametersBindEscapedSelf(sub.parameterClause)
        }
        if let accessor = node.as(AccessorDeclSyntax.self) {
            return accessor.parameters?.name.text == "`self`"
        }
        return false
    }

    static func closureBindsEscapedSelf(_ closure: ClosureExprSyntax) -> Bool {
        if let capture = closure.signature?.capture {
            for item in capture.items {
                if item.name?.text == "`self`"
                    || item.expression.as(DeclReferenceExprSyntax.self)?.baseName.text == "`self`" {
                    return true
                }
            }
        }
        guard let clause = closure.signature?.parameterClause else { return false }
        switch clause {
        case .simpleInput(let shorthand):
            return shorthand.contains { $0.name.text == "`self`" }
        case .parameterClause(let full):
            return full.parameters.contains { ($0.secondName ?? $0.firstName).text == "`self`" }
        }
    }

    static func conditionsBindEscapedSelf(_ conditions: ConditionElementListSyntax) -> Bool {
        conditions.contains(where: conditionElementBindsEscapedSelf)
    }

    static func conditionElementBindsEscapedSelf(_ element: ConditionElementSyntax) -> Bool {
        switch element.condition {
        case .optionalBinding(let binding):
            return patternBindsEscapedSelf(binding.pattern)
        case .matchingPattern(let matching):
            return patternBindsEscapedSelf(matching.pattern)
        default:
            return false
        }
    }

    static func patternBindsEscapedSelf(_ pattern: PatternSyntax) -> Bool {
        if let ident = pattern.as(IdentifierPatternSyntax.self) {
            return ident.identifier.text == "`self`"
        }
        if let tuple = pattern.as(TuplePatternSyntax.self) {
            return tuple.elements.contains { patternBindsEscapedSelf($0.pattern) }
        }
        if let binding = pattern.as(ValueBindingPatternSyntax.self) {
            return patternBindsEscapedSelf(binding.pattern)
        }
        if let exprPattern = pattern.as(ExpressionPatternSyntax.self) {
            return exprContainsEscapedSelfPattern(Syntax(exprPattern.expression))
        }
        return false
    }

    private static func exprContainsEscapedSelfPattern(_ node: Syntax) -> Bool {
        if let patternExpr = node.as(PatternExprSyntax.self) {
            return patternBindsEscapedSelf(patternExpr.pattern)
        }
        return node.children(viewMode: .sourceAccurate).contains(where: exprContainsEscapedSelfPattern)
    }

    private static func parametersBindEscapedSelf(_ clause: FunctionParameterClauseSyntax) -> Bool {
        clause.parameters.contains { ($0.secondName ?? $0.firstName).text == "`self`" }
    }
}

enum FileMutationScanner {
    private static let compoundAssignmentOps: Set<String> = [
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=",
        "&+=", "&-=", "&*=",
    ]

    static func inspectMutation(
        _ node: Syntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        if let seq = node.as(SequenceExprSyntax.self) {
            scanSequenceMutation(seq, scope: scope, into: &summary)
            return
        }
        if let infix = node.as(InfixOperatorExprSyntax.self), isMutationOperator(infix.operator) {
            recordMutation(of: infix.leftOperand, scope: scope, into: &summary)
            return
        }
        if let inOut = node.as(InOutExprSyntax.self) {
            recordMutation(of: inOut.expression, scope: scope, into: &summary)
        }
    }

    private static func scanSequenceMutation(
        _ seq: SequenceExprSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        let elements = Array(seq.elements)
        guard let opIndex = elements.firstIndex(where: isMutationOperator) else { return }
        for index in 0..<opIndex {
            recordMutation(of: elements[index], scope: scope, into: &summary)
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
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        let offset = expr.positionAfterSkippingLeadingTrivia.utf8Offset
        if let ref = expr.as(DeclReferenceExprSyntax.self) {
            let raw = ref.baseName.text
            if raw != "self" {
                let name = SyntaxHelpers.normalizedIdentifier(raw)
                if !scope.localBindings.localNames.contains(name) {
                    summary.mutatedIdentifiers.insert(name)
                }
                if let enclosingType = scope.enclosingType {
                    summary.mutatedQualifiedMembers.insert("\(enclosingType).\(name)")
                    if !scope.localBindings.names.contains(name) {
                        summary.staticMutationSites.append(
                            StaticMutationSite(
                                offset: offset,
                                typePrefix: nil,
                                memberName: name,
                                enclosingType: enclosingType,
                                enclosingDeclOffset: scope.enclosingDeclOffset,
                                isInsideLocalType: scope.isInsideLocalType
                            )
                        )
                    }
                }
            }
            return
        }
        if let member = expr.as(MemberAccessExprSyntax.self) {
            recordMemberMutation(member, scope: scope, into: &summary)
            return
        }
        recordWrappedMutation(of: expr, scope: scope, into: &summary)
    }

    private static func recordMemberMutation(
        _ member: MemberAccessExprSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        let memberName = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        let offset = member.declName.positionAfterSkippingLeadingTrivia.utf8Offset
        guard let rawBase = member.base else { return }
        let base = ExprUnwrapper.unwrapParentheses(rawBase)
        if let baseRef = base.as(DeclReferenceExprSyntax.self) {
            recordDirectBaseMutation(
                rawBaseName: baseRef.baseName.text,
                memberName: memberName,
                offset: offset,
                scope: scope,
                into: &summary
            )
            return
        }
        if let nested = base.as(MemberAccessExprSyntax.self) {
            let normalizedNested = SameTypeInstanceTracker.normalizedQualifiedName(of: ExprSyntax(nested))
            let relativeTarget = "\(normalizedNested).\(memberName)"
            summary.mutatedQualifiedMembers.insert(relativeTarget)
            recordEnclosingPublicMutations(enclosingType: scope.enclosingType, target: relativeTarget, into: &summary)
            let rootName = normalizedNested.split(separator: ".").first.map(String.init) ?? normalizedNested
            if !scope.localBindings.names.contains(rootName) {
                summary.staticMutationSites.append(
                    StaticMutationSite(
                        offset: offset,
                        typePrefix: normalizedNested,
                        memberName: memberName,
                        enclosingType: scope.enclosingType,
                        enclosingDeclOffset: scope.enclosingDeclOffset,
                        isInsideLocalType: scope.isInsideLocalType
                    )
                )
            }
            recordMemberMutation(nested, scope: scope, into: &summary)
        }
    }

    private static func recordDirectBaseMutation(
        rawBaseName: String,
        memberName: String,
        offset: Int,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        if rawBaseName == "Self" || (rawBaseName == "self" && !scope.selfShadowed) {
            if let enclosingType = scope.enclosingType {
                summary.mutatedQualifiedMembers.insert("\(enclosingType).\(memberName)")
                summary.staticMutationSites.append(
                    StaticMutationSite(
                        offset: offset,
                        typePrefix: nil,
                        memberName: memberName,
                        enclosingType: enclosingType,
                        enclosingDeclOffset: scope.enclosingDeclOffset,
                        isInsideLocalType: scope.isInsideLocalType
                    )
                )
            }
            return
        }
        let baseName = SyntaxHelpers.normalizedIdentifier(rawBaseName)
        let target = "\(baseName).\(memberName)"
        summary.mutatedQualifiedMembers.insert(target)
        if let first = baseName.first, first.isLowercase {
            if !scope.localBindings.localNames.contains(baseName) {
                summary.mutatedIdentifiers.insert(baseName)
            }
        } else {
            recordEnclosingPublicMutations(enclosingType: scope.enclosingType, target: target, into: &summary)
        }
        guard !scope.localBindings.names.contains(baseName) else {
            return
        }
        summary.staticMutationSites.append(
            StaticMutationSite(
                offset: offset,
                typePrefix: baseName,
                memberName: memberName,
                enclosingType: scope.enclosingType,
                enclosingDeclOffset: scope.enclosingDeclOffset,
                isInsideLocalType: scope.isInsideLocalType
            )
        )
    }

    private static func recordEnclosingPublicMutations(
        enclosingType: String?,
        target: String,
        into summary: inout FileReferenceSummary
    ) {
        guard let enclosingType, !enclosingType.isEmpty else { return }
        var prefix = enclosingType
        while !prefix.isEmpty {
            summary.mutatedQualifiedMembers.insert("\(prefix).\(target)")
            guard let dot = prefix.lastIndex(of: ".") else { break }
            prefix = String(prefix[..<dot])
        }
    }

    private static func recordWrappedMutation(
        of expr: ExprSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        if let sub = expr.as(SubscriptCallExprSyntax.self) {
            recordMutation(of: sub.calledExpression, scope: scope, into: &summary)
            return
        }
        if let tuple = expr.as(TupleExprSyntax.self) {
            for elem in tuple.elements {
                recordMutation(of: elem.expression, scope: scope, into: &summary)
            }
            return
        }
        if let opt = expr.as(OptionalChainingExprSyntax.self) {
            recordMutation(of: opt.expression, scope: scope, into: &summary)
            return
        }
        if let forced = expr.as(ForceUnwrapExprSyntax.self) {
            recordMutation(of: forced.expression, scope: scope, into: &summary)
        }
    }
}

private enum FileMemberWalker {
    static func walkMember(
        _ member: MemberAccessExprSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) -> TypeQualification? {
        if summary.consume(member, scope: scope) { return nil }
        let base = member.base.map { expression in
            ExprUnwrapper.unwrapTypeExpr(expression) { arguments in
                FileReferenceScanner.walk(Syntax(arguments), scope: scope, into: &summary)
            }
        }
        let prefix: TypeQualification?
        if let parent = base?.as(MemberAccessExprSyntax.self) {
            let head = summary.peelReads(parent)
            let qualification = walkMember(head, scope: scope, into: &summary)
            prefix = head.id == parent.id ? qualification : nil
        } else {
            if let base { FileReferenceScanner.walk(Syntax(base), scope: scope, into: &summary) }
            prefix = base.flatMap(CallReferenceScanner.qualifiedTypePrefix(of:)).map {
                .root(CallDispatchResolver.resolveSelfQualification($0, scope: scope))
            }
        }
        let name = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        let site = CallReferenceScanner.directCallSite(for: member, typeQualification: prefix, scope: scope)
        summary.referencedMemberSites[name, default: []].insert(site)
        if site.callSignature == nil {
            summary.referencedPropertyNames.insert(name)
        }
        guard let prefix, name.first?.isUppercase == true else { return nil }
        return .member(prefix, name)
    }
}

private extension FileReferenceSummary {
    mutating func consume(_ node: some ExprSyntaxProtocol, scope: FileWalkScope) -> Bool {
        guard let path = targets.paths[node.position.utf8Offset], path.end == node.endPosition.utf8Offset,
              path.calls == (node.kind == .functionCallExpr), scope.localBindings.names.contains(path.root) else { return false }
        // A parenthesized or optional target can still supply arguments to the last member.
        if !path.calls, CallReferenceScanner.enclosingDirectCall(of: Syntax(node)) != nil { return false }
        runs.record(.path(path), for: node.id)
        path.record(scope: scope, into: &self)
        return true
    }
}

private enum FileCallWalker {
    static func walk(_ outer: FunctionCallExprSyntax, scope: FileWalkScope, into summary: inout FileReferenceSummary) {
        if summary.consume(outer, scope: scope) { return }
        let call = summary.peelCalls(outer)
        CallReferenceScanner.recordTypeQualifiedCall(call, scope: scope, into: &summary)
        FileReferenceScanner.walk(Syntax(call.calledExpression), scope: scope, into: &summary)
        if call.hasOperands {
            walkOperands(call, scope: scope, into: &summary)
        }
        if case .chain(let run) = summary.runs[outer.id] {
            for operand in run.operands.reversed() {
                walkOperands(operand, scope: scope, into: &summary)
            }
        }
    }

    private static func walkOperands(
        _ call: FunctionCallExprSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        for argument in call.arguments {
            FileReferenceScanner.walk(Syntax(argument.expression), scope: scope, into: &summary)
        }
        if let closure = call.trailingClosure {
            FileReferenceScanner.walk(Syntax(closure), scope: scope, into: &summary)
        }
        for extra in call.additionalTrailingClosures {
            FileReferenceScanner.walk(Syntax(extra.closure), scope: scope, into: &summary)
        }
    }
}
