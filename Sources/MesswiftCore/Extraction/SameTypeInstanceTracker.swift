import SwiftSyntax

struct SameTypeScopeStack {
    private var scopes: [[String: Bool]] = [[:]]
    private var shadowedTypes: [Set<String>] = [[]]

    mutating func push() {
        scopes.append([:])
        shadowedTypes.append([])
    }

    mutating func pop() {
        if scopes.count > 1 {
            scopes.removeLast()
            shadowedTypes.removeLast()
        }
    }

    func topScope() -> [String: Bool] {
        scopes[scopes.count - 1]
    }

    mutating func restoreTopScope(_ scope: [String: Bool]) {
        scopes[scopes.count - 1] = scope
    }

    /// A `self` rebound without a declared type is the owner, as in ``let `self` = box.value``.
    mutating func set(_ name: String, isSameType: Bool, hasDeclaredType: Bool = false) {
        scopes[scopes.count - 1][name] = isSameType || (name == "self" && !hasDeclaredType)
    }

    func topShadowedTypes() -> Set<String> {
        shadowedTypes[shadowedTypes.count - 1]
    }

    mutating func restoreTopShadowedTypes(_ types: Set<String>) {
        shadowedTypes[shadowedTypes.count - 1] = types
    }

    mutating func mergeShadowedTypeBranches(
        _ branchShadowed: [Set<String>],
        onto baseShadowed: Set<String>
    ) {
        guard let first = branchShadowed.first else {
            restoreTopShadowedTypes(baseShadowed)
            return
        }
        var intersection = first
        for branch in branchShadowed.dropFirst() {
            intersection.formIntersection(branch)
        }
        restoreTopShadowedTypes(baseShadowed.union(intersection))
    }

    mutating func shadowType(_ name: String) {
        shadowedTypes[shadowedTypes.count - 1].insert(name)
    }

    func isTypeShadowed(_ name: String) -> Bool {
        shadowedTypes.contains { $0.contains(name) }
    }

    func isRootTypeShadowed(_ qualifiedName: String) -> Bool {
        guard let root = qualifiedName.split(separator: ".").first.map(String.init) else {
            return false
        }
        return isTypeShadowed(root)
    }

    mutating func mergeBranches(
        _ branchScopes: [[String: Bool]],
        onto baseScope: [String: Bool]
    ) {
        restoreTopScope(baseScope)
        var changedNames: Set<String> = []
        for branch in branchScopes {
            for (name, flag) in branch where flag != baseScope[name] {
                changedNames.insert(name)
            }
        }
        var merged = baseScope
        for name in changedNames {
            let outerFlag = contains(name)
            merged[name] = branchScopes.contains { ($0[name] ?? outerFlag) == true }
        }
        restoreTopScope(merged)
    }

    func contains(_ name: String) -> Bool {
        for scope in scopes.reversed() {
            if let flag = scope[name] {
                return flag
            }
        }
        return false
    }
}

enum ExprUnwrapper {
    static func unwrapParentheses(_ expr: ExprSyntax) -> ExprSyntax {
        var current = expr
        while let next = singleUnlabeledElement(of: current) {
            current = next
        }
        return current
    }

    static func curriedLiteralKind(
        for expr: ExprSyntax,
        state: UsageScopeState? = nil
    ) -> CurriedLiteralKind? {
        let unwrapped = unwrapParentheses(expr)
        if let state, SameTypeInstanceTracker.isSameTypeExpr(unwrapped, state: state) {
            return nil
        }
        if let kind = literalKind(of: unwrapped) {
            return kind
        }
        if let state, let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
            if state.resolve(name) != nil, !state.sameTypes.contains(name) {
                return .nonLiteral
            }
        }
        return nil
    }

    private static let literalKindsBySyntax: [SyntaxKind: CurriedLiteralKind] = [
        .integerLiteralExpr: .integer,
        .floatLiteralExpr: .float,
        .stringLiteralExpr: .string,
        .booleanLiteralExpr: .boolean,
        .nilLiteralExpr: .nilLiteral,
        .arrayExpr: .array,
        .dictionaryExpr: .dictionary,
        .closureExpr: .nonLiteral,
    ]

    private static func literalKind(of expr: ExprSyntax) -> CurriedLiteralKind? {
        if let direct = literalKindsBySyntax[expr.kind] {
            return direct
        }
        guard let prefix = expr.as(PrefixOperatorExprSyntax.self),
              prefix.operator.text == "-" || prefix.operator.text == "+" else {
            return nil
        }
        let operand = unwrapParentheses(prefix.expression)
        if operand.is(IntegerLiteralExprSyntax.self) { return .integer }
        if operand.is(FloatLiteralExprSyntax.self) { return .float }
        return nil
    }

    private static func singleUnlabeledElement(of expr: ExprSyntax) -> ExprSyntax? {
        guard let tuple = expr.as(TupleExprSyntax.self),
              tuple.elements.count == 1,
              let only = tuple.elements.first,
              only.label == nil else {
            return nil
        }
        return only.expression
    }
}

enum UsageDeclScanner {
    static func scanVariable(_ variable: VariableDeclSyntax, state: inout UsageScopeState) {
        for binding in variable.bindings {
            let initExpr = binding.initializer?.value
            let isSameType = SameTypeInstanceTracker.isSameTypeBinding(
                typeSyntax: binding.typeAnnotation?.type,
                initExpr: initExpr,
                state: state
            )
            if let initExpr {
                UsageExprScanner.scanRead(initExpr, state: &state)
            }
            UsageAccessorScanner.scanAccessorBlock(binding.accessorBlock, state: &state)
            let declaredType = binding.typeAnnotation.flatMap { TypeAliasExtractor.namedType(from: $0.type) }
            for item in PatternNameExtractor.bindings(from: binding.pattern, converter: state.index.converter) {
                state.declareLocal(
                    name: item.name,
                    line: item.line,
                    isLoopVariable: false,
                    isSelfKeyword: item.isSelfKeyword,
                    typeName: declaredType
                )
                state.sameTypes.set(
                    item.name,
                    isSameType: isSameType,
                    hasDeclaredType: binding.typeAnnotation != nil
                )
            }
        }
    }

    static func scanPatternExpressions(_ pattern: PatternSyntax, state: inout UsageScopeState) {
        if let exprPattern = pattern.as(ExpressionPatternSyntax.self) {
            scanPatternExprNode(Syntax(exprPattern.expression), state: &state)
            return
        }
        if let tuple = pattern.as(TuplePatternSyntax.self) {
            for element in tuple.elements {
                scanPatternExpressions(element.pattern, state: &state)
            }
            return
        }
        if let valueBinding = pattern.as(ValueBindingPatternSyntax.self) {
            scanPatternExpressions(valueBinding.pattern, state: &state)
        }
    }

    private static func scanPatternExprNode(_ node: Syntax, state: inout UsageScopeState) {
        if node.is(PatternExprSyntax.self) {
            return
        }
        if let expr = node.as(ExprSyntax.self) {
            if containsPatternExpr(node) {
                if let call = expr.as(FunctionCallExprSyntax.self) {
                    for arg in call.arguments {
                        scanPatternExprNode(Syntax(arg.expression), state: &state)
                    }
                    return
                }
                for child in node.children(viewMode: .sourceAccurate) {
                    scanPatternExprNode(child, state: &state)
                }
                return
            }
            UsageExprScanner.scanRead(expr, state: &state)
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            scanPatternExprNode(child, state: &state)
        }
    }

    private static func containsPatternExpr(_ node: Syntax) -> Bool {
        if node.is(PatternExprSyntax.self) {
            return true
        }
        return node.children(viewMode: .sourceAccurate).contains(where: containsPatternExpr)
    }
}

enum SameTypeInstanceTracker {
    static func matchesOwnerType(
        _ typeName: String?,
        ownerType: String?,
        sameTypes: SameTypeScopeStack? = nil,
        typeAliases: [String: String] = [:]
    ) -> Bool {
        guard let typeName, let ownerType, !ownerType.isEmpty else {
            return false
        }
        if typeName == "Self" {
            return true
        }
        if let sameTypes, sameTypes.isRootTypeShadowed(typeName) {
            return false
        }
        let resolved = TypeAliasPathResolver.resolve(typeName, ownerType: ownerType, aliases: typeAliases)
        return resolved == ownerType || ownerType.hasSuffix(".\(resolved)")
    }

    static func matchesOwnerType(
        _ typeSyntax: TypeSyntax?,
        ownerType: String?,
        sameTypes: SameTypeScopeStack? = nil,
        typeAliases: [String: String] = [:]
    ) -> Bool {
        guard let typeSyntax else { return false }
        return matchesOwnerType(
            TypeAliasExtractor.namedType(from: typeSyntax),
            ownerType: ownerType,
            sameTypes: sameTypes,
            typeAliases: typeAliases
        )
    }

    static func isSameTypeBinding(
        typeSyntax: TypeSyntax?,
        initExpr: ExprSyntax?,
        state: UsageScopeState
    ) -> Bool {
        if matchesOwnerType(
            typeSyntax,
            ownerType: state.ownerType,
            sameTypes: state.sameTypes,
            typeAliases: state.typeAliases
        ) {
            return true
        }
        guard let initExpr else { return false }
        return isSameTypeExpr(initExpr, state: state)
    }

    static func isSameTypeExpr(_ expr: ExprSyntax, state: UsageScopeState) -> Bool {
        guard let ownerType = state.ownerType else { return false }
        let unwrapped = unwrapExpr(expr)
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            return isSameTypeIdentifier(ref, state: state)
        }
        if let member = unwrapped.as(MemberAccessExprSyntax.self) {
            return isSameTypeSelfMember(member, state: state)
        }
        if let call = unwrapped.as(FunctionCallExprSyntax.self) {
            return isOwnerConstructorCall(
                call.calledExpression,
                ownerType: ownerType,
                sameTypes: state.sameTypes,
                typeAliases: state.typeAliases
            )
        }
        return false
    }

    private static func isSameTypeIdentifier(_ ref: DeclReferenceExprSyntax, state: UsageScopeState) -> Bool {
        if ref.baseName.text == "self", state.resolve("self") == nil {
            return true
        }
        let name = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
        if state.resolve(name) != nil {
            return state.sameTypes.contains(name)
        }
        return state.sameTypeMemberNames.contains(name)
    }

    private static func isSameTypeSelfMember(_ member: MemberAccessExprSyntax, state: UsageScopeState) -> Bool {
        guard let base = member.base,
              unwrapExpr(base).as(DeclReferenceExprSyntax.self)?.baseName.text == "self",
              state.resolve("self") == nil else {
            return false
        }
        let memberName = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        return state.sameTypeMemberNames.contains(memberName)
    }

    static func isSameTypeInitializer(
        _ expr: ExprSyntax,
        ownerType: String,
        typeAliases: [String: String] = [:]
    ) -> Bool {
        let unwrapped = unwrapExpr(expr)
        guard let call = unwrapped.as(FunctionCallExprSyntax.self) else { return false }
        return isOwnerConstructorCall(
            call.calledExpression,
            ownerType: ownerType,
            sameTypes: SameTypeScopeStack(),
            typeAliases: typeAliases
        )
    }

    private static func isOwnerConstructorCall(
        _ expr: ExprSyntax,
        ownerType: String,
        sameTypes: SameTypeScopeStack,
        typeAliases: [String: String]
    ) -> Bool {
        let unwrapped = unwrapExpr(expr)
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            return matchesOwnerType(
                SyntaxHelpers.normalizedIdentifier(ref.baseName.text),
                ownerType: ownerType,
                sameTypes: sameTypes,
                typeAliases: typeAliases
            )
        }
        if let member = unwrapped.as(MemberAccessExprSyntax.self) {
            let leaf = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
            if leaf == "init", let base = member.base {
                return isOwnerConstructorCall(
                    base,
                    ownerType: ownerType,
                    sameTypes: sameTypes,
                    typeAliases: typeAliases
                )
            }
            return matchesOwnerType(
                reference(of: ExprSyntax(member)).typeName,
                ownerType: ownerType,
                sameTypes: sameTypes,
                typeAliases: typeAliases
            )
        }
        return false
    }

    struct Reference {
        let expression: ExprSyntax?
        var path: String

        var typeName: String? { expression == nil ? path : nil }

        func callName(in index: inout SourceIndex) -> CallName {
            guard let expression else { return .path(path) }
            return .expression(index.receiver(expression), suffix: path)
        }
    }

    static func reference(of expr: ExprSyntax) -> Reference {
        let unwrapped = unwrapTypeExpr(expr)
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            return Reference(expression: nil, path: SyntaxHelpers.normalizedIdentifier(ref.baseName.text))
        }
        guard let member = unwrapped.as(MemberAccessExprSyntax.self) else {
            return Reference(expression: unwrapped, path: "")
        }
        var result = member.base.map(reference(of:)) ?? Reference(expression: nil, path: "")
        result.path += "." + SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        return result
    }

    static func normalizedQualifiedName(of expr: ExprSyntax) -> String {
        let name = reference(of: expr)
        guard let expression = name.expression else { return name.path }
        return SyntaxHelpers.trimmedText(of: expression) + name.path
    }

    private static func unwrapTypeExpr(_ expr: ExprSyntax) -> ExprSyntax {
        var current = ExprUnwrapper.unwrapParentheses(expr)
        while let generic = current.as(GenericSpecializationExprSyntax.self) {
            current = ExprUnwrapper.unwrapParentheses(generic.expression)
        }
        return current
    }

    private static func unwrapExpr(_ expr: ExprSyntax) -> ExprSyntax {
        var current = expr
        while let next = unwrapOnce(current) {
            current = next
        }
        return current
    }

    private static func unwrapOnce(_ expr: ExprSyntax) -> ExprSyntax? {
        let deparen = ExprUnwrapper.unwrapParentheses(expr)
        if deparen.id != expr.id { return deparen }
        if let generic = expr.as(GenericSpecializationExprSyntax.self) { return generic.expression }
        if let opt = expr.as(OptionalChainingExprSyntax.self) { return opt.expression }
        if let forced = expr.as(ForceUnwrapExprSyntax.self) { return forced.expression }
        if let tryExpr = expr.as(TryExprSyntax.self) { return tryExpr.expression }
        if let awaitExpr = expr.as(AwaitExprSyntax.self) { return awaitExpr.expression }
        return nil
    }
}
