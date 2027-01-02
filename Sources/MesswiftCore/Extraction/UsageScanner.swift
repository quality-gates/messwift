import SwiftSyntax

struct UsageBinding {
    let name: String
    let line: Int
    let isParameter: Bool
    let isLoopVariable: Bool
    let isInOut: Bool
    let typeName: String?
    let originalParameter: ParameterFacts?
    var isRead: Bool
}

struct UsageScanResult {
    let usage: FunctionUsageFacts
    let readMemberNames: Set<String>
    let calledMemberNames: Set<String>
}

enum ScopeEntry: Equatable {
    case bindings([Int], fallsThrough: Bool = false)
    case shadowed

    var fallsThroughToMember: Bool {
        if case .bindings(_, let fallsThrough) = self {
            return fallsThrough
        }
        return false
    }
}

struct MemberSignatureBuffer {
    var called: [String: Set<CallSignature>] = [:]
    var curried: [String: Set<CallSignature>] = [:]
    var literalCurried: [String: Set<LiteralCurriedArity>] = [:]
    var curriedStatic: [String: Set<CallSignature>] = [:]
    var partialInstanceNames: Set<String> = []

    mutating func recordCurried(
        name: String,
        signature: CallSignature,
        literalKind: CurriedLiteralKind?,
        staticSignature: CallSignature?
    ) {
        if let literalKind {
            literalCurried[name, default: []].insert(
                LiteralCurriedArity(signature: signature, literalKind: literalKind)
            )
        } else {
            curried[name, default: []].insert(signature)
        }
        if let staticSignature {
            curriedStatic[name, default: []].insert(staticSignature)
        }
    }

    func toReferences(read: Set<String>, called: Set<String>) -> TypeMemberReferences {
        TypeMemberReferences(
            readMemberNames: read,
            calledMemberNames: called,
            calledMemberSignatures: self.called,
            curriedMemberSignatures: curried,
            literalCurriedMemberSignatures: literalCurried,
            curriedStaticMemberSignatures: curriedStatic,
            partialInstanceMethodNames: partialInstanceNames
        )
    }
}

struct UsageOwnerContext {
    let ownerType: String?
    let ownerSpellingBytes: Int
    let isStaticContext: Bool
    let sameTypeMemberNames: Set<String>
    let typeAliases: [String: String]

    var selfDispatchKind: CallDispatchKind { isStaticContext ? .staticOnly : .instance }

    init(
        ownerType: String? = nil,
        isStaticContext: Bool = false,
        sameTypeMemberNames: Set<String> = [],
        typeAliases: [String: String] = [:]
    ) {
        self.ownerType = ownerType
        self.ownerSpellingBytes = ownerType.map(TypeAliasPathResolver.MemberPaths.spellingBytes) ?? 0
        self.isStaticContext = isStaticContext
        self.sameTypeMemberNames = sameTypeMemberNames
        self.typeAliases = typeAliases
    }
}

struct UsageScopeState {
    let owner: UsageOwnerContext
    var index: SourceIndex
    var scopes: [[String: ScopeEntry]]
    var sameTypes: SameTypeScopeStack
    var bindings: [UsageBinding]
    var calls: [CallFact]
    var selfFieldAccesses: Set<String>
    var selfMethodCalls: Set<String>
    var readMemberNames: Set<String>
    var calledMemberNames: Set<String>
    var memberSignatures = MemberSignatureBuffer()
    var captureOuterOnly = false

    var ownerType: String? { owner.ownerType }
    var isStaticContext: Bool { owner.isStaticContext }
    var sameTypeMemberNames: Set<String> { owner.sameTypeMemberNames }
    var typeAliases: [String: String] { owner.typeAliases }

    init(
        owner: UsageOwnerContext,
        parameters: [ParameterFacts],
        index: SourceIndex,
        outerShadows: Set<String> = []
    ) {
        self.owner = owner
        self.index = index
        self.scopes = [[:]]
        self.sameTypes = SameTypeScopeStack()
        self.bindings = []
        self.calls = []
        self.selfFieldAccesses = []
        self.selfMethodCalls = []
        self.readMemberNames = []
        self.calledMemberNames = []

        for shadowed in outerShadows {
            scopes[0][shadowed] = .shadowed
        }
        for param in parameters where !param.isWildcard {
            let index = bindings.count
            bindings.append(
                UsageBinding(
                    name: param.name,
                    line: param.line,
                    isParameter: true,
                    isLoopVariable: false,
                    isInOut: param.isInOut,
                    typeName: param.typeName,
                    originalParameter: param,
                    isRead: false
                )
            )
            scopes[0][param.name] = .bindings([index])
            if SameTypeInstanceTracker.matchesOwnerType(
                param.typeName,
                ownerType: owner.ownerType,
                typeAliases: owner.typeAliases
            ) {
                sameTypes.set(param.name, isSameType: true)
            }
        }
    }

    mutating func pushScope() {
        scopes.append([:])
        sameTypes.push()
    }

    mutating func popScope() {
        if scopes.count > 1 {
            scopes.removeLast()
            sameTypes.pop()
        }
    }

    mutating func declareLocal(
        name: String,
        line: Int,
        isLoopVariable: Bool,
        isSelfKeyword: Bool = false,
        typeName: String? = nil
    ) {
        _ = declareLocalReturningIndex(
            name: name,
            line: line,
            isLoopVariable: isLoopVariable,
            isSelfKeyword: isSelfKeyword,
            typeName: typeName
        )
    }

    mutating func declareLocalReturningIndex(
        name: String,
        line: Int,
        isLoopVariable: Bool,
        isSelfKeyword: Bool = false,
        typeName: String? = nil
    ) -> Int? {
        if isSelfKeyword {
            return nil
        }
        if captureOuterOnly {
            declareShadow(name: name)
            return nil
        }
        let index = bindings.count
        bindings.append(
            UsageBinding(
                name: name,
                line: line,
                isParameter: false,
                isLoopVariable: isLoopVariable,
                isInOut: false,
                typeName: typeName,
                originalParameter: nil,
                isRead: false
            )
        )
        scopes[scopes.count - 1][name] = .bindings([index])
        sameTypes.set(name, isSameType: false)
        return index
    }

    mutating func bindExisting(name: String, index: Int) {
        scopes[scopes.count - 1][name] = .bindings([index])
    }

    mutating func bindIndices(name: String, indices: [Int]) {
        scopes[scopes.count - 1][name] = .bindings(indices)
    }

    mutating func declareShadow(name: String) {
        scopes[scopes.count - 1][name] = .shadowed
        sameTypes.set(name, isSameType: false)
    }

    mutating func markIdentifierRead(_ name: String, isEscaped: Bool = false) {
        if let entry = resolve(name) {
            UsageScopeHelpers.markEntryRead(entry, inOutOnly: false, bindings: &bindings)
            if !entry.fallsThroughToMember { return }
        }
        guard isCandidateSelfMember(name, isEscaped: isEscaped) else { return }
        selfFieldAccesses.insert(name)
        readMemberNames.insert(name)
    }

    mutating func markIdentifierWrite(_ name: String, isEscaped: Bool = false) {
        if let entry = resolve(name) {
            UsageScopeHelpers.markEntryRead(entry, inOutOnly: true, bindings: &bindings)
            if !entry.fallsThroughToMember { return }
        }
        guard isCandidateSelfMember(name, isEscaped: isEscaped) else { return }
        selfFieldAccesses.insert(name)
    }

    mutating func markSelfFieldRead(_ name: String) {
        selfFieldAccesses.insert(name)
        readMemberNames.insert(name)
    }

    mutating func markSelfFieldWrite(_ name: String) {
        selfFieldAccesses.insert(name)
    }

    mutating func markTypeMemberRead(_ name: String) {
        readMemberNames.insert(name)
    }

    mutating func markLabeledMethodRef(
        _ name: String,
        signature: CallSignature
    ) {
        calledMemberNames.insert(name)
        memberSignatures.called[name, default: []].insert(signature)
    }

    mutating func markTypeMemberCall(
        name: String,
        qualifiedName: CallName,
        line: Int,
        signature: CallSignature
    ) {
        appendCall(
            CallFact(
                name: name,
                qualifiedName: qualifiedName,
                line: line,
                isSelfCall: false,
                argumentCount: signature.argumentCount
            )
        )
        calledMemberNames.insert(name)
        memberSignatures.called[name, default: []].insert(signature)
    }

    mutating func markCurriedTypeMemberCall(
        name: String,
        qualifiedName: CallName,
        line: Int,
        signature: CallSignature,
        literalKind: CurriedLiteralKind?,
        staticSignature: CallSignature?
    ) {
        appendCall(
            CallFact(
                name: name,
                qualifiedName: qualifiedName,
                line: line,
                isSelfCall: false,
                argumentCount: signature.argumentCount
            )
        )
        calledMemberNames.insert(name)
        memberSignatures.recordCurried(
            name: name,
            signature: signature,
            literalKind: literalKind,
            staticSignature: staticSignature
        )
    }

    mutating func markPartialInstanceMethod(_ name: String) {
        calledMemberNames.insert(name)
        memberSignatures.partialInstanceNames.insert(name)
    }

    mutating func markCall(
        name: String,
        qualifiedName: CallName,
        line: Int,
        isSelfCall: Bool,
        isUnqualified: Bool,
        signature: CallSignature,
        isEscaped: Bool = false
    ) {
        if isSelfCall {
            appendCall(
                CallFact(
                    name: name,
                    qualifiedName: qualifiedName,
                    line: line,
                    isSelfCall: true,
                    argumentCount: signature.argumentCount
                )
            )
            selfMethodCalls.insert(name)
            calledMemberNames.insert(name)
            memberSignatures.called[name, default: []].insert(signature)
            return
        }
        if isUnqualified, let entry = resolve(name) {
            UsageScopeHelpers.markEntryRead(entry, inOutOnly: false, bindings: &bindings)
            if !entry.fallsThroughToMember {
                appendCall(
                    CallFact(
                        name: name,
                        qualifiedName: qualifiedName,
                        line: line,
                        isSelfCall: false,
                        isShadowed: true,
                        argumentCount: signature.argumentCount
                    )
                )
                return
            }
        }
        appendCall(
            CallFact(
                name: name,
                qualifiedName: qualifiedName,
                line: line,
                isSelfCall: false,
                argumentCount: signature.argumentCount
            )
        )
        guard isUnqualified else { return }
        if isCandidateSelfMember(name, isEscaped: isEscaped) {
            selfMethodCalls.insert(name)
            calledMemberNames.insert(name)
            memberSignatures.called[name, default: []].insert(signature)
        }
    }

    private mutating func appendCall(_ call: CallFact) {
        if !captureOuterOnly {
            calls.append(call)
        }
    }

    func memberReferences() -> TypeMemberReferences {
        memberSignatures.toReferences(read: readMemberNames, called: calledMemberNames)
    }

    func resolve(_ name: String) -> ScopeEntry? {
        for scope in scopes.reversed() {
            if let entry = scope[name] {
                return entry
            }
        }
        return nil
    }

    private func isCandidateSelfMember(_ name: String, isEscaped: Bool = false) -> Bool {
        ownerType != nil && UsageScopeHelpers.isCandidateMember(name, isEscaped: isEscaped)
    }
}

private enum UsageScopeHelpers {
    private static let nonMemberNames: Set<String> = ["self", "Self", "super", "_"]

    static func isCandidateMember(_ name: String, isEscaped: Bool = false) -> Bool {
        guard let first = name.first else {
            return false
        }
        if !isEscaped && nonMemberNames.contains(name) {
            return false
        }
        return !first.isUppercase
    }

    static func markEntryRead(
        _ entry: ScopeEntry,
        inOutOnly: Bool,
        bindings: inout [UsageBinding]
    ) {
        guard case .bindings(let indices, _) = entry else { return }
        for index in indices where !inOutOnly || bindings[index].isInOut {
            bindings[index].isRead = true
        }
    }
}

private enum UsageResultBuilder {
    static func build(
        from state: UsageScopeState,
        wrappedField: String?,
        emptyCatchLines: [Int],
        loopCountHits: [LoopCountHit]
    ) -> UsageScanResult {
        let unreadParams = state.bindings
            .filter { $0.isParameter && !$0.isRead }
            .compactMap(\.originalParameter)
        let locals = state.bindings
            .filter { !$0.isParameter }
            .map {
                LocalBindingFacts(
                    name: $0.name,
                    line: $0.line,
                    isLoopVariable: $0.isLoopVariable,
                    isRead: $0.isRead
                )
            }
        let usage = FunctionUsageFacts(
            unreadParameters: unreadParams,
            locals: locals,
            calls: state.calls,
            selfFieldAccesses: state.selfFieldAccesses,
            selfMethodCalls: state.selfMethodCalls,
            wrappedAccessorField: wrappedField,
            emptyCatchLines: emptyCatchLines,
            loopCountHits: loopCountHits,
            memberReferences: state.memberReferences()
        )
        return UsageScanResult(
            usage: usage,
            readMemberNames: state.readMemberNames,
            calledMemberNames: state.calledMemberNames
        )
    }
}

private enum ScopeBranchMerger {
    static func merge(
        branchScopes: [[String: ScopeEntry]],
        onto baseScope: [String: ScopeEntry],
        resolveOuter: (String) -> ScopeEntry?
    ) -> [String: ScopeEntry] {
        var merged = baseScope
        var reboundNames: Set<String> = []
        for branch in branchScopes {
            for (name, entry) in branch where entry != baseScope[name] {
                reboundNames.insert(name)
            }
        }
        for name in reboundNames {
            merged[name] = mergeName(
                name,
                branchScopes: branchScopes,
                baseEntry: baseScope[name],
                outerEntry: resolveOuter(name)
            )
        }
        return merged
    }

    private static func mergeName(
        _ name: String,
        branchScopes: [[String: ScopeEntry]],
        baseEntry: ScopeEntry?,
        outerEntry: ScopeEntry?
    ) -> ScopeEntry {
        var indices: [Int] = []
        var fallsThrough = false
        var sawUnrebound = false

        for branch in branchScopes {
            let entry = branch[name]
            if entry == baseEntry {
                sawUnrebound = true
            } else if let entry {
                mergeEntry(entry, into: &indices, fallsThrough: &fallsThrough)
            }
        }
        if sawUnrebound {
            mergeEntry(outerEntry, into: &indices, fallsThrough: &fallsThrough)
        }
        if indices.isEmpty && !fallsThrough {
            return .shadowed
        }
        return .bindings(indices, fallsThrough: fallsThrough)
    }

    private static func mergeEntry(
        _ entry: ScopeEntry?,
        into indices: inout [Int],
        fallsThrough: inout Bool
    ) {
        switch entry {
        case .bindings(let incoming, let incomingFallsThrough):
            for value in incoming where !indices.contains(value) {
                indices.append(value)
            }
            if incomingFallsThrough {
                fallsThrough = true
            }
        case .shadowed:
            break
        case nil:
            fallsThrough = true
        }
    }
}

private enum BlockDeclHoister {
    static func hoist(_ item: CodeBlockItemSyntax, state: inout UsageScopeState) {
        guard case .decl(let decl) = item.item else { return }
        if let fn = decl.as(FunctionDeclSyntax.self) {
            state.declareShadow(name: SyntaxHelpers.normalizedIdentifier(fn.name.text))
            return
        }
        if let localType = localTypeDeclName(of: decl) {
            state.sameTypes.shadowType(localType)
            return
        }
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            hoistExhaustiveIfConfigDecls(ifConfig, state: &state)
        }
    }

    private static func hoistExhaustiveIfConfigDecls(
        _ ifConfig: IfConfigDeclSyntax,
        state: inout UsageScopeState
    ) {
        let (fnNames, typeNames) = collectExhaustiveHoistedDecls(ifConfig)
        for fnName in fnNames {
            state.declareShadow(name: fnName)
        }
        for typeName in typeNames {
            state.sameTypes.shadowType(typeName)
        }
    }

    private static func collectExhaustiveHoistedDecls(
        _ ifConfig: IfConfigDeclSyntax
    ) -> (functions: Set<String>, types: Set<String>) {
        guard ifConfig.clauses.contains(where: { $0.poundKeyword.tokenKind == .poundElse }) else {
            return ([], [])
        }
        var fnIntersection: Set<String>?
        var typeIntersection: Set<String>?
        for clause in ifConfig.clauses {
            let (fns, types) = collectDirectHoistedDecls(in: clause)
            fnIntersection = fnIntersection?.intersection(fns) ?? fns
            typeIntersection = typeIntersection?.intersection(types) ?? types
        }
        return (fnIntersection ?? [], typeIntersection ?? [])
    }

    private static func collectDirectHoistedDecls(
        in clause: IfConfigClauseSyntax
    ) -> (functions: Set<String>, types: Set<String>) {
        guard case .statements(let statements) = clause.elements else { return ([], []) }
        var functions: Set<String> = []
        var types: Set<String> = []
        for item in statements {
            guard case .decl(let decl) = item.item else { continue }
            if let fn = decl.as(FunctionDeclSyntax.self) {
                functions.insert(SyntaxHelpers.normalizedIdentifier(fn.name.text))
            } else if let localType = localTypeDeclName(of: decl) {
                types.insert(localType)
            } else if let nestedIf = decl.as(IfConfigDeclSyntax.self) {
                let (nestedFns, nestedTypes) = collectExhaustiveHoistedDecls(nestedIf)
                functions.formUnion(nestedFns)
                types.formUnion(nestedTypes)
            }
        }
        return (functions, types)
    }

    private static func localTypeDeclName(of decl: DeclSyntax) -> String? {
        if let cls = decl.as(ClassDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(cls.name.text) }
        if let str = decl.as(StructDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(str.name.text) }
        if let enm = decl.as(EnumDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(enm.name.text) }
        if let act = decl.as(ActorDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(act.name.text) }
        if let alias = decl.as(TypeAliasDeclSyntax.self) { return SyntaxHelpers.normalizedIdentifier(alias.name.text) }
        return nil
    }
}

enum UsageAccessorScanner {
    static func scanAccessor(
        _ accessor: AccessorDeclSyntax,
        parameters: [ParameterFacts],
        owner: UsageOwnerContext,
        controlFlow: ControlFlowResult,
        index: SourceIndex
    ) -> UsageScanResult {
        var state = UsageScopeState(
            owner: owner,
            parameters: parameters,
            index: index
        )
        scanAccessor(accessor, state: &state)
        return UsageResultBuilder.build(
            from: state,
            wrappedField: nil,
            emptyCatchLines: controlFlow.emptyCatchLines,
            loopCountHits: controlFlow.loopCountHits
        )
    }

    static func scanAccessorBlock(
        _ accessorBlock: AccessorBlockSyntax?,
        state: inout UsageScopeState
    ) {
        guard let accessorBlock else { return }
        switch accessorBlock.accessors {
        case .getter(let stmts):
            state.pushScope()
            UsageScanner.scanStatements(stmts, state: &state)
            state.popScope()
        case .accessors(let list):
            for accessor in list {
                scanAccessor(accessor, state: &state)
            }
        }
    }

    private static func scanAccessor(_ accessor: AccessorDeclSyntax, state: inout UsageScopeState) {
        guard let body = accessor.body else { return }
        state.pushScope()
        declareAccessorImplicitParam(for: accessor, state: &state)
        UsageScanner.scanStatements(body.statements, state: &state)
        state.popScope()
    }

    private static func declareAccessorImplicitParam(
        for accessor: AccessorDeclSyntax,
        state: inout UsageScopeState
    ) {
        if let raw = accessor.parameters?.name.text {
            if raw != "_" {
                state.declareShadow(name: SyntaxHelpers.normalizedIdentifier(raw))
            }
            return
        }
        switch accessor.accessorSpecifier.tokenKind {
        case .keyword(.set), .keyword(.willSet):
            state.declareShadow(name: "newValue")
        case .keyword(.didSet):
            state.declareShadow(name: "oldValue")
        default:
            break
        }
    }
}

enum UsageScanner {
    static func scan(
        statements: CodeBlockItemListSyntax,
        parameters: [ParameterFacts],
        owner: UsageOwnerContext,
        controlFlow: ControlFlowResult,
        index: SourceIndex,
        outerShadows: Set<String> = []
    ) -> UsageScanResult {
        var state = UsageScopeState(
            owner: owner,
            parameters: parameters,
            index: index,
            outerShadows: outerShadows
        )
        state.pushScope()
        scanStatements(statements, state: &state)
        state.popScope()

        let wrapped = AccessorDetector.detectWrappedField(
            statements: statements,
            parameters: parameters,
            ownerType: owner.ownerType,
            isStatic: owner.isStaticContext
        )
        return UsageResultBuilder.build(
            from: state,
            wrappedField: wrapped,
            emptyCatchLines: controlFlow.emptyCatchLines,
            loopCountHits: controlFlow.loopCountHits
        )
    }

    static func scanStatements(
        _ statements: CodeBlockItemListSyntax,
        state: inout UsageScopeState
    ) {
        for item in statements {
            BlockDeclHoister.hoist(item, state: &state)
        }
        for item in statements {
            scanItem(item, state: &state)
        }
    }

    private static func scanItem(_ item: CodeBlockItemSyntax, state: inout UsageScopeState) {
        switch item.item {
        case .stmt(let stmt):
            scanStmt(stmt, state: &state)
        case .expr(let expr):
            UsageExprScanner.scanRead(expr, state: &state)
        case .decl(let decl):
            scanDecl(decl, state: &state)
        }
    }

    private static func scanDecl(_ decl: DeclSyntax, state: inout UsageScopeState) {
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            scanIfConfigStatements(ifConfig, state: &state)
            return
        }
        if let variable = decl.as(VariableDeclSyntax.self) {
            UsageDeclScanner.scanVariable(variable, state: &state)
            return
        }
        if let localFunc = decl.as(FunctionDeclSyntax.self) {
            state.declareShadow(name: SyntaxHelpers.normalizedIdentifier(localFunc.name.text))
            if let body = localFunc.body {
                let previousCapture = state.captureOuterOnly
                state.captureOuterOnly = true
                state.pushScope()
                for param in SyntaxHelpers.parameters(from: localFunc.signature.parameterClause, converter: state.index.converter)
                where !param.isWildcard {
                    state.declareShadow(name: param.name)
                    let isSameType = SameTypeInstanceTracker.matchesOwnerType(
                        param.typeName,
                        ownerType: state.ownerType,
                        sameTypes: state.sameTypes,
                        typeAliases: state.typeAliases
                    )
                    state.sameTypes.set(param.name, isSameType: isSameType, hasDeclaredType: true)
                }
                scanStatements(body.statements, state: &state)
                state.popScope()
                state.captureOuterOnly = previousCapture
            }
        }
    }

    private static func scanIfConfigStatements(
        _ ifConfig: IfConfigDeclSyntax,
        state: inout UsageScopeState
    ) {
        let topIndex = state.scopes.count - 1
        let baseScope = state.scopes[topIndex]
        let baseSameTypes = state.sameTypes.topScope()
        let baseShadowedTypes = state.sameTypes.topShadowedTypes()
        var branchScopes: [[String: ScopeEntry]] = []
        var branchSameTypes: [[String: Bool]] = []
        var branchShadowedTypes: [Set<String>] = []
        var hasUnconditionalElse = false
        for clause in ifConfig.clauses {
            if clause.condition == nil {
                hasUnconditionalElse = true
            }
            if case .statements(let stmts) = clause.elements {
                state.scopes[topIndex] = baseScope
                state.sameTypes.restoreTopScope(baseSameTypes)
                state.sameTypes.restoreTopShadowedTypes(baseShadowedTypes)
                scanStatements(stmts, state: &state)
                branchScopes.append(state.scopes[topIndex])
                branchSameTypes.append(state.sameTypes.topScope())
                branchShadowedTypes.append(state.sameTypes.topShadowedTypes())
            } else {
                branchScopes.append(baseScope)
                branchSameTypes.append(baseSameTypes)
                branchShadowedTypes.append(baseShadowedTypes)
            }
        }
        if !hasUnconditionalElse {
            branchScopes.append(baseScope)
            branchSameTypes.append(baseSameTypes)
            branchShadowedTypes.append(baseShadowedTypes)
        }
        state.scopes[topIndex] = baseScope
        state.scopes[topIndex] = ScopeBranchMerger.merge(
            branchScopes: branchScopes,
            onto: baseScope,
            resolveOuter: { state.resolve($0) }
        )
        state.sameTypes.mergeBranches(branchSameTypes, onto: baseSameTypes)
        state.sameTypes.mergeShadowedTypeBranches(branchShadowedTypes, onto: baseShadowedTypes)
    }

    private static func scanStmt(_ stmt: StmtSyntax, state: inout UsageScopeState) {
        if let labeled = stmt.as(LabeledStmtSyntax.self) {
            scanStmt(labeled.statement, state: &state)
            return
        }
        if let exprStmt = stmt.as(ExpressionStmtSyntax.self) {
            UsageExprScanner.scanRead(exprStmt.expression, state: &state)
            return
        }
        if let ret = stmt.as(ReturnStmtSyntax.self) {
            if let expr = ret.expression {
                UsageExprScanner.scanRead(expr, state: &state)
            }
            return
        }
        if let thrown = stmt.as(ThrowStmtSyntax.self) {
            UsageExprScanner.scanRead(thrown.expression, state: &state)
            return
        }
        UsageControlScanner.scanControlStmt(stmt, state: &state)
    }
}

enum UsageControlScanner {
    static func scanControlStmt(_ stmt: StmtSyntax, state: inout UsageScopeState) {
        if let guardStmt = stmt.as(GuardStmtSyntax.self) {
            state.pushScope()
            let bound = scanConditionsCollectingIndices(guardStmt.conditions, state: &state)
            state.popScope()
            state.pushScope()
            UsageScanner.scanStatements(guardStmt.body.statements, state: &state)
            state.popScope()
            for entry in bound {
                if let index = entry.index {
                    state.bindExisting(name: entry.name, index: index)
                } else {
                    state.declareShadow(name: entry.name)
                }
                state.sameTypes.set(entry.name, isSameType: entry.isSameType)
            }
            return
        }
        if let deferStmt = stmt.as(DeferStmtSyntax.self) {
            state.pushScope()
            UsageScanner.scanStatements(deferStmt.body.statements, state: &state)
            state.popScope()
            return
        }
        scanLoopOrDoStmt(stmt, state: &state)
    }

    static func scanConditions(
        _ conditions: ConditionElementListSyntax,
        state: inout UsageScopeState
    ) {
        for element in conditions {
            for binding in scanConditionElement(element, state: &state) {
                state.declareLocal(
                    name: binding.name,
                    line: binding.line,
                    isLoopVariable: false,
                    isSelfKeyword: binding.isSelfKeyword
                )
                if !binding.isSelfKeyword {
                    state.sameTypes.set(binding.name, isSameType: binding.isSameType)
                }
            }
        }
    }

    private static func scanConditionsCollectingIndices(
        _ conditions: ConditionElementListSyntax,
        state: inout UsageScopeState
    ) -> [(name: String, index: Int?, isSameType: Bool)] {
        var collected: [(name: String, index: Int?, isSameType: Bool)] = []
        for element in conditions {
            for binding in scanConditionElement(element, state: &state) {
                guard !binding.isSelfKeyword else { continue }
                let index = state.declareLocalReturningIndex(
                    name: binding.name,
                    line: binding.line,
                    isLoopVariable: false,
                    isSelfKeyword: false
                )
                state.sameTypes.set(binding.name, isSameType: binding.isSameType)
                collected.append((binding.name, index, binding.isSameType))
            }
        }
        return collected
    }

    private static func scanConditionElement(
        _ element: ConditionElementSyntax,
        state: inout UsageScopeState
    ) -> [(name: String, line: Int, isSameType: Bool, isSelfKeyword: Bool)] {
        switch element.condition {
        case .expression(let expr):
            UsageExprScanner.scanRead(expr, state: &state)
            return []
        case .optionalBinding(let binding):
            return scanOptionalBindingCondition(binding, state: &state)
        case .matchingPattern(let matching):
            UsageDeclScanner.scanPatternExpressions(matching.pattern, state: &state)
            UsageExprScanner.scanRead(matching.initializer.value, state: &state)
            return PatternNameExtractor.bindings(from: matching.pattern, converter: state.index.converter)
                .map { ($0.name, $0.line, false, $0.isSelfKeyword) }
        case .availability:
            return []
        }
    }

    private static func scanOptionalBindingCondition(
        _ binding: OptionalBindingConditionSyntax,
        state: inout UsageScopeState
    ) -> [(name: String, line: Int, isSameType: Bool, isSelfKeyword: Bool)] {
        let items = PatternNameExtractor.bindings(from: binding.pattern, converter: state.index.converter)
        let isSameType: Bool
        if let initExpr = binding.initializer?.value {
            isSameType = SameTypeInstanceTracker.isSameTypeBinding(
                typeSyntax: binding.typeAnnotation?.type,
                initExpr: initExpr,
                state: state
            )
            UsageExprScanner.scanRead(initExpr, state: &state)
        } else {
            isSameType = isShorthandSameType(items, state: state)
            for item in items where !item.isSelfKeyword {
                state.markIdentifierRead(item.name, isEscaped: item.isEscaped)
            }
        }
        return items.map { ($0.name, $0.line, isSameType, $0.isSelfKeyword) }
    }

    private static func isShorthandSameType(
        _ items: [PatternBindingName],
        state: UsageScopeState
    ) -> Bool {
        guard items.count == 1 else { return false }
        let only = items[0]
        if only.isSelfKeyword { return true }
        if state.resolve(only.name) != nil {
            return state.sameTypes.contains(only.name)
        }
        return state.sameTypeMemberNames.contains(only.name)
    }

    private static func scanLoopOrDoStmt(_ stmt: StmtSyntax, state: inout UsageScopeState) {
        if let forStmt = stmt.as(ForStmtSyntax.self) {
            UsageDeclScanner.scanPatternExpressions(forStmt.pattern, state: &state)
            UsageExprScanner.scanRead(forStmt.sequence, state: &state)
            state.pushScope()
            let isSameType = SameTypeInstanceTracker.matchesOwnerType(
                forStmt.typeAnnotation?.type,
                ownerType: state.ownerType,
                sameTypes: state.sameTypes,
                typeAliases: state.typeAliases
            )
            for (name, line) in PatternNameExtractor.names(from: forStmt.pattern, converter: state.index.converter) {
                state.declareLocal(name: name, line: line, isLoopVariable: true)
                state.sameTypes.set(
                    name,
                    isSameType: isSameType,
                    hasDeclaredType: forStmt.typeAnnotation != nil
                )
            }
            if let whereExpr = forStmt.whereClause?.condition {
                UsageExprScanner.scanRead(whereExpr, state: &state)
            }
            UsageScanner.scanStatements(forStmt.body.statements, state: &state)
            state.popScope()
            return
        }
        if let whileStmt = stmt.as(WhileStmtSyntax.self) {
            state.pushScope()
            scanConditions(whileStmt.conditions, state: &state)
            UsageScanner.scanStatements(whileStmt.body.statements, state: &state)
            state.popScope()
            return
        }
        if let repeatStmt = stmt.as(RepeatStmtSyntax.self) {
            state.pushScope()
            UsageScanner.scanStatements(repeatStmt.body.statements, state: &state)
            state.popScope()
            UsageExprScanner.scanRead(repeatStmt.condition, state: &state)
            return
        }
        if let doStmt = stmt.as(DoStmtSyntax.self) {
            scanDoStmt(doStmt, state: &state)
        }
    }

    private static func scanDoStmt(_ doStmt: DoStmtSyntax, state: inout UsageScopeState) {
        state.pushScope()
        UsageScanner.scanStatements(doStmt.body.statements, state: &state)
        state.popScope()
        for clause in doStmt.catchClauses {
            state.pushScope()
            bindCatchItems(clause.catchItems, state: &state)
            UsageScanner.scanStatements(clause.body.statements, state: &state)
            state.popScope()
        }
    }

    private static func bindCatchItems(_ items: CatchItemListSyntax, state: inout UsageScopeState) {
        if items.isEmpty {
            state.declareShadow(name: "error")
            return
        }
        for item in items {
            if let pattern = item.pattern {
                UsageDeclScanner.scanPatternExpressions(pattern, state: &state)
            }
        }
        var declaredInCatch: Set<String> = []
        for item in items {
            if let pattern = item.pattern {
                for (name, line) in PatternNameExtractor.names(from: pattern, converter: state.index.converter) {
                    if declaredInCatch.insert(name).inserted {
                        state.declareLocal(name: name, line: line, isLoopVariable: false)
                    }
                }
            } else {
                state.declareShadow(name: "error")
            }
            if let whereExpr = item.whereClause?.condition {
                UsageExprScanner.scanRead(whereExpr, state: &state)
            }
        }
    }
}

enum UsageBranchScanner {
    static func scanIfExpr(_ ifExpr: IfExprSyntax, state: inout UsageScopeState) {
        state.pushScope()
        UsageControlScanner.scanConditions(ifExpr.conditions, state: &state)
        UsageScanner.scanStatements(ifExpr.body.statements, state: &state)
        state.popScope()
        if let elseBody = ifExpr.elseBody {
            switch elseBody {
            case .codeBlock(let block):
                state.pushScope()
                UsageScanner.scanStatements(block.statements, state: &state)
                state.popScope()
            case .ifExpr(let elseIf):
                scanIfExpr(elseIf, state: &state)
            }
        }
    }

    static func scanSwitchExpr(_ switchExpr: SwitchExprSyntax, state: inout UsageScopeState) {
        UsageExprScanner.scanRead(switchExpr.subject, state: &state)
        var incomingFallthrough: [String: [Int]] = [:]
        scanSwitchCaseList(switchExpr.cases, incomingFallthrough: &incomingFallthrough, state: &state)
    }

    private static func scanSwitchCaseList(
        _ cases: SwitchCaseListSyntax,
        incomingFallthrough: inout [String: [Int]],
        state: inout UsageScopeState
    ) {
        for element in cases {
            switch element {
            case .switchCase(let switchCase):
                state.pushScope()
                let caseBindings: [String: [Int]]
                if case .case(let label) = switchCase.label {
                    caseBindings = bindSwitchItems(
                        label.caseItems,
                        incomingFallthrough: incomingFallthrough,
                        state: &state
                    )
                } else {
                    caseBindings = [:]
                }
                UsageScanner.scanStatements(switchCase.statements, state: &state)
                state.popScope()
                incomingFallthrough = containsFallthrough(Syntax(switchCase.statements))
                    ? caseBindings
                    : [:]
            case .ifConfigDecl(let ifConfig):
                incomingFallthrough = scanSwitchIfConfig(
                    ifConfig,
                    incomingFallthrough: incomingFallthrough,
                    state: &state
                )
            }
        }
    }

    private static func scanSwitchIfConfig(
        _ ifConfig: IfConfigDeclSyntax,
        incomingFallthrough: [String: [Int]],
        state: inout UsageScopeState
    ) -> [String: [Int]] {
        var merged: [String: [Int]] = [:]
        var hasUnconditionalElse = false
        for clause in ifConfig.clauses {
            if clause.condition == nil {
                hasUnconditionalElse = true
            }
            var branchIncoming = incomingFallthrough
            if case .switchCases(let nested) = clause.elements {
                scanSwitchCaseList(nested, incomingFallthrough: &branchIncoming, state: &state)
            }
            mergeFallthroughMap(branchIncoming, into: &merged)
        }
        if !hasUnconditionalElse {
            mergeFallthroughMap(incomingFallthrough, into: &merged)
        }
        return merged
    }

    private static func mergeFallthroughMap(
        _ incoming: [String: [Int]],
        into target: inout [String: [Int]]
    ) {
        for (name, indices) in incoming {
            var list = target[name] ?? []
            for index in indices where !list.contains(index) {
                list.append(index)
            }
            target[name] = list
        }
    }

    static func scanClosure(_ closure: ClosureExprSyntax, state: inout UsageScopeState) {
        var captures: [(name: String, isSameType: Bool)] = []
        if let capture = closure.signature?.capture {
            for item in capture.items {
                let isSameType = SameTypeInstanceTracker.isSameTypeExpr(item.expression, state: state)
                UsageExprScanner.scanRead(item.expression, state: &state)
                if let raw = item.name?.text {
                    if raw != "_" {
                        captures.append((SyntaxHelpers.normalizedIdentifier(raw), isSameType))
                    }
                } else if let ref = item.expression.as(DeclReferenceExprSyntax.self) {
                    let raw = ref.baseName.text
                    if raw != "_" && raw != "self" {
                        captures.append((SyntaxHelpers.normalizedIdentifier(raw), isSameType))
                    }
                }
            }
        }
        state.pushScope()
        for entry in captures {
            state.declareShadow(name: entry.name)
            state.sameTypes.set(entry.name, isSameType: entry.isSameType)
        }
        bindClosureParameters(closure.signature?.parameterClause, state: &state)
        UsageScanner.scanStatements(closure.statements, state: &state)
        state.popScope()
    }

    private static func bindSwitchItems(
        _ items: SwitchCaseItemListSyntax,
        incomingFallthrough: [String: [Int]],
        state: inout UsageScopeState
    ) -> [String: [Int]] {
        for item in items {
            UsageDeclScanner.scanPatternExpressions(item.pattern, state: &state)
        }
        var ownBindings: [String: Int] = [:]
        for item in items {
            for (name, line) in PatternNameExtractor.names(from: item.pattern, converter: state.index.converter) {
                guard ownBindings[name] == nil else { continue }
                if let index = state.declareLocalReturningIndex(name: name, line: line, isLoopVariable: false) {
                    ownBindings[name] = index
                }
            }
            if let whereExpr = item.whereClause?.condition {
                UsageExprScanner.scanRead(whereExpr, state: &state)
            }
        }
        var declaredInCase: [String: [Int]] = [:]
        for (name, index) in ownBindings {
            let indices = (incomingFallthrough[name] ?? []) + [index]
            state.bindIndices(name: name, indices: indices)
            declaredInCase[name] = indices
        }
        return declaredInCase
    }

    private static func containsFallthrough(_ node: Syntax) -> Bool {
        if node.is(FallThroughStmtSyntax.self) {
            return true
        }
        if node.is(SwitchExprSyntax.self)
            || node.is(ClosureExprSyntax.self)
            || node.is(FunctionDeclSyntax.self) {
            return false
        }
        for child in node.children(viewMode: .sourceAccurate) where containsFallthrough(child) {
            return true
        }
        return false
    }

    private static func bindClosureParameters(
        _ clause: ClosureSignatureSyntax.ParameterClause?,
        state: inout UsageScopeState
    ) {
        guard let clause else { return }
        switch clause {
        case .simpleInput(let shorthand):
            for param in shorthand where param.name.text != "_" {
                state.declareShadow(name: SyntaxHelpers.normalizedIdentifier(param.name.text))
            }
        case .parameterClause(let full):
            for param in full.parameters {
                let raw = (param.secondName ?? param.firstName).text
                guard raw != "_" else { continue }
                let name = SyntaxHelpers.normalizedIdentifier(raw)
                state.declareShadow(name: name)
                let isSameType = SameTypeInstanceTracker.matchesOwnerType(
                    param.type,
                    ownerType: state.ownerType,
                    sameTypes: state.sameTypes,
                    typeAliases: state.typeAliases
                )
                state.sameTypes.set(name, isSameType: isSameType, hasDeclaredType: param.type != nil)
            }
        }
    }
}

enum UsageExprScanner {
    static func scanRead(_ expr: ExprSyntax, state: inout UsageScopeState) {
        if let run = state.index.runs[expr.id], run.scan(into: &state) { return }
        if let ref = expr.as(DeclReferenceExprSyntax.self) {
            scanReference(ref, state: &state)
            return
        }
        if let seq = expr.as(SequenceExprSyntax.self) {
            scanSequence(seq, state: &state)
            return
        }
        if let call = expr.as(FunctionCallExprSyntax.self) {
            scanCall(call, state: &state)
            return
        }
        if let member = expr.as(MemberAccessExprSyntax.self) {
            UsageMemberScanner.scanMemberAccess(member, state: &state)
            return
        }
        scanComplexExpr(expr, state: &state)
    }

    private static func scanReference(_ ref: DeclReferenceExprSyntax, state: inout UsageScopeState) {
        let raw = ref.baseName.text
        if raw != "_" {
            let name = SyntaxHelpers.normalizedIdentifier(raw)
            if let explicitLabels = CallArgumentExtractor.explicitDeclLabels(from: ref.argumentNames),
               state.resolve(name) == nil {
                state.selfMethodCalls.insert(name)
                state.markLabeledMethodRef(
                    name,
                    signature: CallSignature(
                        labels: explicitLabels,
                        dispatch: state.owner.selfDispatchKind,
                        exactMatch: true
                    )
                )
                return
            }
            state.markIdentifierRead(name, isEscaped: raw.hasPrefix("`"))
        }
    }

    static func scanWriteTarget(_ expr: ExprSyntax, state: inout UsageScopeState) {
        if let ref = expr.as(DeclReferenceExprSyntax.self) {
            let raw = ref.baseName.text
            if raw != "_" {
                state.markIdentifierWrite(
                    SyntaxHelpers.normalizedIdentifier(raw),
                    isEscaped: raw.hasPrefix("`")
                )
            }
            return
        }
        if let member = expr.as(MemberAccessExprSyntax.self) {
            UsageMemberScanner.scanMemberWriteTarget(member, state: &state)
            return
        }
        if let tuple = expr.as(TupleExprSyntax.self) {
            for elem in tuple.elements {
                scanWriteTarget(elem.expression, state: &state)
            }
            return
        }
        if let sub = expr.as(SubscriptCallExprSyntax.self) {
            scanRead(sub.calledExpression, state: &state)
            for arg in sub.arguments {
                scanRead(arg.expression, state: &state)
            }
            return
        }
        scanWrappedWriteTarget(expr, state: &state)
    }

    static func scanChildren(_ node: Syntax, state: inout UsageScopeState) {
        for child in node.children(viewMode: .sourceAccurate) {
            if let expr = child.as(ExprSyntax.self) {
                scanRead(expr, state: &state)
            } else {
                scanChildren(child, state: &state)
            }
        }
    }

    private static func scanWrappedWriteTarget(_ expr: ExprSyntax, state: inout UsageScopeState) {
        if let opt = expr.as(OptionalChainingExprSyntax.self) {
            scanWriteTarget(opt.expression, state: &state)
            return
        }
        if let forced = expr.as(ForceUnwrapExprSyntax.self) {
            scanWriteTarget(forced.expression, state: &state)
            return
        }
        if expr.is(DiscardAssignmentExprSyntax.self) {
            return
        }
        scanRead(expr, state: &state)
    }

    private static func scanComplexExpr(_ expr: ExprSyntax, state: inout UsageScopeState) {
        if let ifExpr = expr.as(IfExprSyntax.self) {
            UsageBranchScanner.scanIfExpr(ifExpr, state: &state)
            return
        }
        if let switchExpr = expr.as(SwitchExprSyntax.self) {
            UsageBranchScanner.scanSwitchExpr(switchExpr, state: &state)
            return
        }
        if let closure = expr.as(ClosureExprSyntax.self) {
            UsageBranchScanner.scanClosure(closure, state: &state)
            return
        }
        if let keyPath = expr.as(KeyPathExprSyntax.self) {
            UsageMemberScanner.scanKeyPath(keyPath, state: &state)
            return
        }
        if let infix = expr.as(InfixOperatorExprSyntax.self), infix.operator.is(AssignmentExprSyntax.self) {
            scanWriteTarget(infix.leftOperand, state: &state)
            scanRead(infix.rightOperand, state: &state)
            return
        }
        scanChildren(Syntax(expr), state: &state)
    }

    private static func scanSequence(_ seq: SequenceExprSyntax, state: inout UsageScopeState) {
        let elements = Array(seq.elements)
        if let eqIndex = elements.firstIndex(where: { $0.is(AssignmentExprSyntax.self) }) {
            for index in 0..<eqIndex {
                scanWriteTarget(elements[index], state: &state)
            }
            for index in (eqIndex + 1)..<elements.count {
                scanRead(elements[index], state: &state)
            }
            return
        }
        for element in elements {
            scanRead(element, state: &state)
        }
    }

    private static func scanCall(_ call: FunctionCallExprSyntax, state: inout UsageScopeState) {
        if !call.hasOperands {
            UsageMemberScanner.scanCallTarget(call.calledExpression, signature: CallSignature(labels: []), state: &state)
            return
        }
        let signature = CallArgumentExtractor.signature(of: call)
        let singleUnlabeled = CallArgumentExtractor.singleUnlabeledArgument(of: call)
        UsageMemberScanner.scanCallTarget(
            call.calledExpression,
            signature: signature,
            singleUnlabeledArg: singleUnlabeled,
            state: &state
        )
        scanOperands(call, state: &state)
    }

    static func scanOperands(_ call: FunctionCallExprSyntax, state: inout UsageScopeState) {
        for arg in call.arguments {
            scanRead(arg.expression, state: &state)
        }
        if let trailing = call.trailingClosure {
            UsageBranchScanner.scanClosure(trailing, state: &state)
        }
        for extra in call.additionalTrailingClosures {
            UsageBranchScanner.scanClosure(extra.closure, state: &state)
        }
    }
}

enum UsageMemberScanner {
    static func scanMemberAccess(_ member: MemberAccessExprSyntax, state: inout UsageScopeState) {
        guard let base = member.base else { return }
        let name = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        let explicitLabels = CallArgumentExtractor.explicitDeclLabels(from: member.declName.argumentNames)
        if isSelfReference(base, state: state) {
            if let explicitLabels {
                state.selfMethodCalls.insert(name)
                state.markLabeledMethodRef(
                    name,
                    signature: CallSignature(
                        labels: explicitLabels,
                        dispatch: state.owner.selfDispatchKind,
                        exactMatch: true
                    )
                )
            } else {
                state.markSelfFieldRead(name)
            }
            return
        }
        if isSelfTypeReference(base, state: state) {
            if let explicitLabels {
                state.markLabeledMethodRef(
                    name,
                    signature: CallSignature(labels: explicitLabels, dispatch: .any, exactMatch: true)
                )
            } else {
                state.markTypeMemberRead(name)
            }
            return
        }
        if SameTypeInstanceTracker.isSameTypeExpr(base, state: state) {
            if let explicitLabels {
                state.markLabeledMethodRef(
                    name,
                    signature: CallSignature(labels: explicitLabels, dispatch: .instance, exactMatch: true)
                )
            } else {
                state.markTypeMemberRead(name)
            }
        }
        UsageExprScanner.scanRead(base, state: &state)
    }

    static func scanMemberWriteTarget(_ member: MemberAccessExprSyntax, state: inout UsageScopeState) {
        guard let base = member.base else { return }
        if isSelfReference(base, state: state) {
            state.markSelfFieldWrite(SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text))
            return
        }
        if isSelfTypeReference(base, state: state) {
            return
        }
        UsageExprScanner.scanRead(base, state: &state)
    }

    static func scanKeyPath(_ keyPath: KeyPathExprSyntax, state: inout UsageScopeState) {
        let ownRoot = keyPath.root == nil || SameTypeInstanceTracker.matchesOwnerType(
            keyPath.root, ownerType: state.ownerType, sameTypes: state.sameTypes, typeAliases: state.typeAliases
        )
        for (index, component) in keyPath.components.enumerated() {
            if case .property(let prop) = component.component {
                if index > 0 || ownRoot {
                    state.markTypeMemberRead(SyntaxHelpers.normalizedIdentifier(prop.declName.baseName.text))
                }
            } else {
                UsageExprScanner.scanChildren(Syntax(component), state: &state)
            }
        }
    }

    static func scanCallTarget(
        _ target: ExprSyntax,
        signature: CallSignature,
        singleUnlabeledArg: ExprSyntax? = nil,
        state: inout UsageScopeState
    ) {
        let unwrapped = unwrapExpr(target)
        let start = state.index.start(of: unwrapped)
        let line = state.index.converter.location(for: start).line
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            let raw = ref.baseName.text
            let name = SyntaxHelpers.normalizedIdentifier(raw)
            let explicitLabels = CallArgumentExtractor.explicitDeclLabels(from: ref.argumentNames)
            let callSig = CallSignature(
                labels: explicitLabels ?? signature.labels,
                dispatch: state.owner.selfDispatchKind,
                exactMatch: explicitLabels != nil
            )
            state.markCall(
                name: name,
                qualifiedName: .path(name),
                line: line,
                isSelfCall: false,
                isUnqualified: true,
                signature: callSig,
                isEscaped: raw.hasPrefix("`")
            )
            return
        }
        if let member = unwrapped.as(MemberAccessExprSyntax.self) {
            scanMemberCallTarget(
                member,
                line: line,
                signature: signature,
                singleUnlabeledArg: singleUnlabeledArg,
                state: &state
            )
            return
        }
        if CurriedSelfTypeCallScanner.scan(unwrapped, line: line, signature: signature, state: &state) {
            return
        }
        UsageExprScanner.scanRead(target, state: &state)
    }

    private static func scanMemberCallTarget(
        _ member: MemberAccessExprSyntax,
        line: Int,
        signature: CallSignature,
        singleUnlabeledArg: ExprSyntax?,
        state: inout UsageScopeState
    ) {
        let name = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        let explicitLabels = CallArgumentExtractor.explicitDeclLabels(from: member.declName.argumentNames)
        let effectiveLabels = explicitLabels ?? signature.labels
        let exact = explicitLabels != nil
        if let base = member.base, isSelfReference(base, state: state) {
            state.markCall(
                name: name,
                qualifiedName: .path("self.\(name)"),
                line: line,
                isSelfCall: true,
                isUnqualified: false,
                signature: CallSignature(
                    labels: effectiveLabels,
                    dispatch: state.owner.selfDispatchKind,
                    exactMatch: exact
                )
            )
            return
        }
        let qualified = SameTypeInstanceTracker.reference(of: ExprSyntax(member)).callName(in: &state.index)
        if let base = member.base, isSelfTypeReference(base, state: state) {
            recordSelfTypeMemberCall(
                name: name,
                qualifiedName: qualified,
                line: line,
                labels: effectiveLabels,
                exact: exact,
                singleUnlabeledArg: singleUnlabeledArg,
                state: &state
            )
            return
        }
        if let base = member.base, SameTypeInstanceTracker.isSameTypeExpr(base, state: state) {
            state.markTypeMemberCall(
                name: name,
                qualifiedName: qualified,
                line: line,
                signature: CallSignature(labels: effectiveLabels, dispatch: .instance, exactMatch: exact)
            )
            UsageExprScanner.scanRead(base, state: &state)
            return
        }
        state.markCall(
            name: name,
            qualifiedName: qualified,
            line: line,
            isSelfCall: false,
            isUnqualified: false,
            signature: CallSignature(labels: effectiveLabels, dispatch: .any, exactMatch: exact)
        )
        if let base = member.base {
            UsageExprScanner.scanRead(base, state: &state)
        }
    }

    private static func recordSelfTypeMemberCall(
        name: String,
        qualifiedName: CallName,
        line: Int,
        labels: [CallArgumentLabel],
        exact: Bool,
        singleUnlabeledArg: ExprSyntax?,
        state: inout UsageScopeState
    ) {
        let argTypeName = singleUnlabeledArg.flatMap { CurriedSelfTypeCallScanner.resolveArgType($0, state: state) }
        let isSameType = singleUnlabeledArg.map {
            SameTypeInstanceTracker.isSameTypeExpr($0, state: state)
        } ?? false
        let dispatch: CallDispatchKind = (exact && singleUnlabeledArg != nil) ? .any : .staticOnly
        state.markTypeMemberCall(
            name: name,
            qualifiedName: qualifiedName,
            line: line,
            signature: CallSignature(
                labels: labels,
                dispatch: dispatch,
                exactMatch: exact,
                singleArgTypeName: argTypeName
            )
        )
        if !exact && isSameType {
            state.markPartialInstanceMethod(name)
        }
    }

    static func unwrapExpr(_ expr: ExprSyntax) -> ExprSyntax {
        var current = expr
        while true {
            let deparen = ExprUnwrapper.unwrapParentheses(current)
            if deparen.id != current.id {
                current = deparen
            } else if let opt = current.as(OptionalChainingExprSyntax.self) {
                current = opt.expression
            } else if let forced = current.as(ForceUnwrapExprSyntax.self) {
                current = forced.expression
            } else {
                return current
            }
        }
    }

    private static func isSelfReference(_ expr: ExprSyntax, state: UsageScopeState) -> Bool {
        unwrapExpr(expr).as(DeclReferenceExprSyntax.self)?.baseName.text == "self"
            && state.resolve("self") == nil
    }

    static func isSelfTypeReference(_ expr: ExprSyntax, state: UsageScopeState) -> Bool {
        SameTypeInstanceTracker.matchesOwnerType(
            SameTypeInstanceTracker.Reference.ownerCandidate(expr, owner: state.owner, index: state.index),
            ownerType: state.ownerType,
            sameTypes: state.sameTypes,
            typeAliases: state.typeAliases
        )
    }
}

private enum CurriedSelfTypeCallScanner {
    static func scan(
        _ target: ExprSyntax,
        line: Int,
        signature: CallSignature,
        state: inout UsageScopeState
    ) -> Bool {
        guard let innerCall = target.as(FunctionCallExprSyntax.self),
              let receiverArg = CallArgumentExtractor.singleUnlabeledArgument(of: innerCall),
              let member = UsageMemberScanner.unwrapExpr(innerCall.calledExpression).as(MemberAccessExprSyntax.self),
              let base = member.base,
              UsageMemberScanner.isSelfTypeReference(base, state: state) else {
            return false
        }
        let name = SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        let qualified = SameTypeInstanceTracker.reference(of: ExprSyntax(member)).callName(in: &state.index)
        let explicitLabels = CallArgumentExtractor.explicitDeclLabels(from: member.declName.argumentNames)
        let argTypeName = resolveArgType(receiverArg, state: state)
        let staticSignature = buildStaticSignature(explicitLabels: explicitLabels, argTypeName: argTypeName)
        state.markCurriedTypeMemberCall(
            name: name,
            qualifiedName: qualified,
            line: line,
            signature: CallSignature(
                labels: explicitLabels ?? signature.labels,
                dispatch: .instance,
                exactMatch: explicitLabels != nil,
                singleArgTypeName: argTypeName
            ),
            literalKind: ExprUnwrapper.curriedLiteralKind(for: receiverArg, state: state),
            staticSignature: staticSignature
        )
        UsageExprScanner.scanRead(receiverArg, state: &state)
        return true
    }

    static func resolveArgType(_ expr: ExprSyntax, state: UsageScopeState) -> String? {
        if SameTypeInstanceTracker.isSameTypeExpr(expr, state: state) {
            return state.ownerType
        }
        guard let ref = UsageMemberScanner.unwrapExpr(expr).as(DeclReferenceExprSyntax.self),
              case .bindings(let ids, _) = state.resolve(SyntaxHelpers.normalizedIdentifier(ref.baseName.text)) else {
            return nil
        }
        return ids.compactMap { state.bindings[$0].typeName }.first
    }

    private static func buildStaticSignature(
        explicitLabels: [CallArgumentLabel]?,
        argTypeName: String?
    ) -> CallSignature? {
        guard let explicitLabels else {
            return CallSignature(
                labels: [.unlabeled()],
                dispatch: .staticOnly,
                singleArgTypeName: argTypeName
            )
        }
        guard explicitLabels.count == 1 else { return nil }
        return CallSignature(
            labels: explicitLabels,
            dispatch: .staticOnly,
            exactMatch: true,
            singleArgTypeName: argTypeName
        )
    }
}

enum AccessorDetector {
    static func detectWrappedField(
        statements: CodeBlockItemListSyntax,
        parameters: [ParameterFacts],
        ownerType: String?,
        isStatic: Bool
    ) -> String? {
        guard ownerType != nil, !isStatic, statements.count == 1, let only = statements.first else {
            return nil
        }
        if parameters.isEmpty {
            return detectGetterField(only)
        }
        if parameters.count == 1, !parameters[0].isWildcard {
            return detectSetterField(only, paramName: parameters[0].name)
        }
        return nil
    }

    private static func detectGetterField(_ item: CodeBlockItemSyntax) -> String? {
        let expr: ExprSyntax?
        switch item.item {
        case .stmt(let stmt):
            expr = stmt.as(ReturnStmtSyntax.self)?.expression
        case .expr(let bareExpr):
            expr = bareExpr
        case .decl:
            expr = nil
        }
        guard let expr else { return nil }
        return fieldName(from: expr)
    }

    private static func detectSetterField(_ item: CodeBlockItemSyntax, paramName: String) -> String? {
        let expr: ExprSyntax?
        switch item.item {
        case .expr(let bareExpr):
            expr = bareExpr
        case .stmt(let stmt):
            expr = stmt.as(ExpressionStmtSyntax.self)?.expression
        case .decl:
            expr = nil
        }
        guard let expr else { return nil }
        return assignedField(from: expr, paramName: paramName)
    }

    private static func assignedField(from expr: ExprSyntax, paramName: String) -> String? {
        guard let seq = ExprUnwrapper.unwrapParentheses(expr).as(SequenceExprSyntax.self) else { return nil }
        let elements = Array(seq.elements)
        guard elements.count == 3,
              elements[1].is(AssignmentExprSyntax.self),
              let rhs = ExprUnwrapper.unwrapParentheses(elements[2]).as(DeclReferenceExprSyntax.self),
              SyntaxHelpers.normalizedIdentifier(rhs.baseName.text) == paramName else {
            return nil
        }
        return fieldName(from: elements[0], allowUnqualifiedMatching: paramName)
    }

    private static func fieldName(from expr: ExprSyntax, allowUnqualifiedMatching: String? = nil) -> String? {
        let unwrapped = ExprUnwrapper.unwrapParentheses(expr)
        if let member = unwrapped.as(MemberAccessExprSyntax.self),
           let base = member.base,
           ExprUnwrapper.unwrapParentheses(base).as(DeclReferenceExprSyntax.self)?.baseName.text == "self" {
            return SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text)
        }
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
            if name != "self", name != allowUnqualifiedMatching {
                return name
            }
        }
        return nil
    }
}
