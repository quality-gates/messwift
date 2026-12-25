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

struct FileWalkScope {
    var enclosingType: String?
    var selfShadowed = false
    var localBindingOffsets: [String: Int] = [:]
}

enum FileReferenceScanner {
    static func scan(tree: SourceFileSyntax) -> FileReferenceSummary {
        var summary = FileReferenceSummary()
        walk(Syntax(tree), scope: FileWalkScope(), into: &summary)
        return summary
    }

    static func walk(
        _ node: Syntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        if FileScopeWalker.walkScopedNode(node, scope: scope, into: &summary) {
            return
        }
        let nextScope = updatedScope(for: node, current: scope)
        if handlePureAssignment(node, scope: nextScope, into: &summary) {
            return
        }
        inspectNode(node, scope: nextScope, into: &summary)
        for child in node.children(viewMode: .sourceAccurate) {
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
        if let member = node.as(MemberAccessExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
            let offset = member.declName.positionAfterSkippingLeadingTrivia.utf8Offset
            let site = CallReferenceScanner.directCallSite(for: member, offset: offset, scope: scope)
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
        FileMutationScanner.inspectMutation(node, scope: scope, into: &summary)
    }

    private static func updatedScope(for node: Syntax, current: FileWalkScope) -> FileWalkScope {
        if let typeName = declaredTypeName(of: node) {
            let qualified = current.enclosingType.map { "\($0).\(typeName)" } ?? typeName
            return FileWalkScope(enclosingType: qualified, selfShadowed: false, localBindingOffsets: [:])
        }
        var next = current
        if !next.selfShadowed, SelfShadowScanner.nodeShadowsSelf(node) {
            next.selfShadowed = true
        }
        ReceiverOriginResolver.recordNodeBindingOffsets(from: node, into: &next.localBindingOffsets)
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
            walkBlock(block, scope: scope, into: &summary)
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

    static func walkBlock(
        _ statements: CodeBlockItemListSyntax,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        var current = scope
        if hasEscapedSelfFunction(in: statements) {
            current.selfShadowed = true
        }
        for item in statements {
            if case .decl(let decl) = item.item, let variable = decl.as(VariableDeclSyntax.self) {
                walkVariableDecl(variable, scope: &current, into: &summary)
                continue
            }
            FileReferenceScanner.walk(Syntax(item), scope: current, into: &summary)
            if guardItemShadowsSelf(item) {
                current.selfShadowed = true
            }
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

    private static func guardItemShadowsSelf(_ item: CodeBlockItemSyntax) -> Bool {
        guard case .stmt(let stmt) = item.item, let guardStmt = stmt.as(GuardStmtSyntax.self) else {
            return false
        }
        return SelfShadowScanner.conditionsBindEscapedSelf(guardStmt.conditions)
    }

    private static func walkVariableDecl(
        _ variable: VariableDeclSyntax,
        scope: inout FileWalkScope,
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
            ReceiverOriginResolver.recordBindingOffsets(
                from: binding.pattern,
                initializer: binding.initializer?.value,
                into: &scope
            )
            if let accessorBlock = binding.accessorBlock {
                FileReferenceScanner.walk(Syntax(accessorBlock), scope: scope, into: &summary)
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
            if case .optionalBinding(let binding) = element.condition {
                ReceiverOriginResolver.recordBindingOffsets(
                    from: binding.pattern,
                    initializer: binding.initializer?.value,
                    preserveExistingOnShorthand: binding.initializer == nil,
                    into: &scope
                )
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
        if let capture = closure.signature?.capture {
            for item in capture.items {
                FileReferenceScanner.walk(Syntax(item.expression), scope: scope, into: &summary)
            }
        }
        var bodyScope = scope
        if SelfShadowScanner.closureBindsEscapedSelf(closure) {
            bodyScope.selfShadowed = true
        }
        ReceiverOriginResolver.recordClosureBindingOffsets(from: closure, into: &bodyScope.localBindingOffsets)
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
        ReceiverOriginResolver.recordBindingOffsets(from: forStmt.pattern, initializer: nil, into: &loopScope)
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
        for item in catchClause.catchItems {
            var itemScope = scope
            if let pattern = item.pattern {
                FileReferenceScanner.walk(Syntax(pattern), scope: scope, into: &summary)
                if SelfShadowScanner.patternBindsEscapedSelf(pattern) {
                    itemScope.selfShadowed = true
                    catchScope.selfShadowed = true
                }
            }
            if let whereClause = item.whereClause {
                FileReferenceScanner.walk(Syntax(whereClause), scope: itemScope, into: &summary)
            }
        }
        FileScopeWalker.walkBlock(catchClause.body.statements, scope: catchScope, into: &summary)
    }
}

private enum ReceiverOriginResolver {
    static func originOffset(
        for base: ExprSyntax?,
        offset: Int,
        scope: FileWalkScope
    ) -> Int? {
        guard let base else { return nil }
        let unwrapped = unwrapReceiver(base)
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            return scope.localBindingOffsets[SyntaxHelpers.normalizedIdentifier(ref.baseName.text)]
        }
        if let call = unwrapped.as(FunctionCallExprSyntax.self),
           isConstructorReceiver(call.calledExpression) {
            return offset
        }
        return nil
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

    private static func isConstructorReceiver(_ expr: ExprSyntax) -> Bool {
        let unwrapped = ExprUnwrapper.unwrapParentheses(expr)
        if CallReferenceScanner.qualifiedTypePrefix(of: unwrapped) != nil {
            return true
        }
        if let member = unwrapped.as(MemberAccessExprSyntax.self),
           SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text) == "init",
           let base = member.base {
            return CallReferenceScanner.qualifiedTypePrefix(of: base) != nil
        }
        return false
    }
    static func recordBindingOffsets(
        from pattern: PatternSyntax,
        initializer: ExprSyntax?,
        preserveExistingOnShorthand: Bool = false,
        into scope: inout FileWalkScope
    ) {
        let aliasOffset: Int?
        if let initializer,
           let ref = unwrapReceiver(initializer).as(DeclReferenceExprSyntax.self) {
            aliasOffset = scope.localBindingOffsets[SyntaxHelpers.normalizedIdentifier(ref.baseName.text)]
        } else {
            aliasOffset = nil
        }
        collectBindingOffsets(
            from: pattern,
            overrideOffset: aliasOffset,
            preserveExisting: preserveExistingOnShorthand,
            into: &scope.localBindingOffsets
        )
    }

    static func recordNodeBindingOffsets(
        from node: Syntax,
        into offsets: inout [String: Int]
    ) {
        if let fn = node.as(FunctionDeclSyntax.self) {
            recordParameterClauseOffsets(fn.signature.parameterClause, into: &offsets)
        } else if let initDecl = node.as(InitializerDeclSyntax.self) {
            recordParameterClauseOffsets(initDecl.signature.parameterClause, into: &offsets)
        } else if let sub = node.as(SubscriptDeclSyntax.self) {
            recordParameterClauseOffsets(sub.parameterClause, into: &offsets)
        } else if let accessor = node.as(AccessorDeclSyntax.self), let param = accessor.parameters?.name {
            recordTokenOffset(param, into: &offsets)
        }
    }

    static func recordClosureBindingOffsets(
        from closure: ClosureExprSyntax,
        into offsets: inout [String: Int]
    ) {
        guard let clause = closure.signature?.parameterClause else { return }
        switch clause {
        case .simpleInput(let shorthand):
            for param in shorthand {
                recordTokenOffset(param.name, into: &offsets)
            }
        case .parameterClause(let full):
            for param in full.parameters {
                recordTokenOffset(param.secondName ?? param.firstName, into: &offsets)
            }
        }
    }

    private static func recordParameterClauseOffsets(
        _ clause: FunctionParameterClauseSyntax,
        into offsets: inout [String: Int]
    ) {
        for param in clause.parameters {
            recordTokenOffset(param.secondName ?? param.firstName, into: &offsets)
        }
    }

    private static func recordTokenOffset(_ token: TokenSyntax, into offsets: inout [String: Int]) {
        let raw = token.text
        guard raw != "_" else { return }
        offsets[SyntaxHelpers.normalizedIdentifier(raw)] = token.positionAfterSkippingLeadingTrivia.utf8Offset
    }

    private static func collectBindingOffsets(
        from pattern: PatternSyntax,
        overrideOffset: Int?,
        preserveExisting: Bool,
        into offsets: inout [String: Int]
    ) {
        if let ident = pattern.as(IdentifierPatternSyntax.self) {
            let raw = ident.identifier.text
            if raw != "_" {
                let name = SyntaxHelpers.normalizedIdentifier(raw)
                if preserveExisting, offsets[name] != nil {
                    return
                }
                offsets[name] = overrideOffset ?? ident.identifier.positionAfterSkippingLeadingTrivia.utf8Offset
            }
            return
        }
        if let tuple = pattern.as(TuplePatternSyntax.self) {
            for element in tuple.elements {
                collectBindingOffsets(
                    from: element.pattern,
                    overrideOffset: nil,
                    preserveExisting: preserveExisting,
                    into: &offsets
                )
            }
            return
        }
        if let binding = pattern.as(ValueBindingPatternSyntax.self) {
            collectBindingOffsets(
                from: binding.pattern,
                overrideOffset: overrideOffset,
                preserveExisting: preserveExisting,
                into: &offsets
            )
        }
    }
}

private enum CallReferenceScanner {
    static func directCallSite(
        for member: MemberAccessExprSyntax,
        offset: Int,
        scope: FileWalkScope
    ) -> CallSiteFact {
        let isTypeQualified = member.base.flatMap(qualifiedTypePrefix(of:)) != nil
        let receiverOrigin = isTypeQualified
            ? nil
            : ReceiverOriginResolver.originOffset(for: member.base, offset: offset, scope: scope)
        guard let innerCall = enclosingDirectCall(of: Syntax(member)) else {
            return CallSiteFact(
                offset: offset,
                argumentCount: nil,
                curriedArgumentCount: nil,
                literalCurriedKind: nil,
                isTypeQualified: isTypeQualified,
                receiverOriginOffset: receiverOrigin
            )
        }
        let argCount = callArgumentCount(innerCall)
        let curried = isTypeQualified ? enclosingCurriedCallInfo(for: innerCall) : nil
        return CallSiteFact(
            offset: offset,
            argumentCount: argCount,
            curriedArgumentCount: curried?.argumentCount,
            literalCurriedKind: curried?.literalKind,
            isTypeQualified: isTypeQualified,
            receiverOriginOffset: receiverOrigin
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

    private static func enclosingCurriedCallInfo(
        for innerCall: FunctionCallExprSyntax
    ) -> (argumentCount: Int, literalKind: CurriedLiteralKind?)? {
        guard let receiver = singleUnlabeledArgument(of: innerCall),
              let outerCall = enclosingDirectCall(of: Syntax(innerCall)) else {
            return nil
        }
        return (
            argumentCount: callArgumentCount(outerCall),
            literalKind: ExprUnwrapper.curriedLiteralKind(for: receiver)
        )
    }

    private static func singleUnlabeledArgument(of call: FunctionCallExprSyntax) -> ExprSyntax? {
        guard call.arguments.count == 1,
              let only = call.arguments.first,
              only.label == nil,
              call.trailingClosure == nil,
              call.additionalTrailingClosures.isEmpty else {
            return nil
        }
        return only.expression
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
        let curried = enclosingCurriedCallInfo(for: call)
        summary.typeQualifiedCalls.insert(qualified)
        summary.typeQualifiedCallSites[qualified, default: []].insert(
            CallSiteFact(
                offset: offset,
                argumentCount: callArgumentCount(call),
                curriedArgumentCount: curried?.argumentCount,
                literalCurriedKind: curried?.literalKind,
                isTypeQualified: true
            )
        )
    }

    static func qualifiedTypePrefix(of expr: ExprSyntax) -> String? {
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
        if let ref = expr.as(DeclReferenceExprSyntax.self) {
            let raw = ref.baseName.text
            if raw != "self" {
                let name = SyntaxHelpers.normalizedIdentifier(raw)
                summary.mutatedIdentifiers.insert(name)
                if let enclosingType = scope.enclosingType {
                    summary.mutatedQualifiedMembers.insert("\(enclosingType).\(name)")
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
        guard let rawBase = member.base else { return }
        let base = ExprUnwrapper.unwrapParentheses(rawBase)
        if let baseRef = base.as(DeclReferenceExprSyntax.self) {
            recordDirectBaseMutation(
                rawBaseName: baseRef.baseName.text,
                memberName: memberName,
                scope: scope,
                into: &summary
            )
            return
        }
        if let nested = base.as(MemberAccessExprSyntax.self) {
            summary.mutatedQualifiedMembers.insert("\(nested.trimmedDescription).\(memberName)")
            recordMemberMutation(nested, scope: scope, into: &summary)
        }
    }

    private static func recordDirectBaseMutation(
        rawBaseName: String,
        memberName: String,
        scope: FileWalkScope,
        into summary: inout FileReferenceSummary
    ) {
        if rawBaseName == "Self" || (rawBaseName == "self" && !scope.selfShadowed) {
            if let enclosingType = scope.enclosingType {
                summary.mutatedQualifiedMembers.insert("\(enclosingType).\(memberName)")
            }
            return
        }
        let baseName = SyntaxHelpers.normalizedIdentifier(rawBaseName)
        summary.mutatedQualifiedMembers.insert("\(baseName).\(memberName)")
        if let first = baseName.first, first.isLowercase {
            summary.mutatedIdentifiers.insert(baseName)
        } else if let enclosingType = scope.enclosingType {
            summary.mutatedQualifiedMembers.insert("\(enclosingType).\(baseName).\(memberName)")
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
