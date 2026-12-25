import SwiftSyntax

struct DeclarationAccumulator {
    var typeFragments: [TypeFragment] = []
    var freeFunctions: [FunctionFacts] = []
    var globals: [GlobalVarFacts] = []
    var typeAliasTargets: [String: String] = [:]
    var privateTypeAliasTargets: [String: String] = [:]
}

struct TypeSignatureClauses {
    let inheritance: InheritanceClauseSyntax?
    let genericParams: GenericParameterClauseSyntax?
    let genericWhere: GenericWhereClauseSyntax?
}

struct TypeHeader {
    let qualifiedName: String
    let kind: TypeKind
    let isExtension: Bool
    let access: AccessLevel
    let span: SourceSpan
    let clauses: TypeSignatureClauses
    let memberBlock: MemberBlockSyntax

    var memberByteRange: Range<Int> {
        memberBlock.positionAfterSkippingLeadingTrivia.utf8Offset..<memberBlock.endPosition.utf8Offset
    }
}

enum TypeHeaderFactory {
    static func make(
        from decl: DeclSyntax,
        parentPrefix: String?,
        context: ExtractionContext
    ) -> TypeHeader? {
        if let cls = decl.as(ClassDeclSyntax.self) {
            return makeHeader(
                name: cls.name.text,
                parentPrefix: parentPrefix,
                kind: .classDecl,
                modifiers: cls.modifiers,
                clauses: TypeSignatureClauses(
                    inheritance: cls.inheritanceClause,
                    genericParams: cls.genericParameterClause,
                    genericWhere: cls.genericWhereClause
                ),
                memberBlock: cls.memberBlock,
                node: Syntax(cls),
                context: context
            )
        }
        if let str = decl.as(StructDeclSyntax.self) {
            return makeHeader(
                name: str.name.text,
                parentPrefix: parentPrefix,
                kind: .structDecl,
                modifiers: str.modifiers,
                clauses: TypeSignatureClauses(
                    inheritance: str.inheritanceClause,
                    genericParams: str.genericParameterClause,
                    genericWhere: str.genericWhereClause
                ),
                memberBlock: str.memberBlock,
                node: Syntax(str),
                context: context
            )
        }
        return makeSecondary(from: decl, parentPrefix: parentPrefix, context: context)
    }

    private static func makeSecondary(
        from decl: DeclSyntax,
        parentPrefix: String?,
        context: ExtractionContext
    ) -> TypeHeader? {
        if let enm = decl.as(EnumDeclSyntax.self) {
            return makeHeader(
                name: enm.name.text,
                parentPrefix: parentPrefix,
                kind: .enumDecl,
                modifiers: enm.modifiers,
                clauses: TypeSignatureClauses(
                    inheritance: enm.inheritanceClause,
                    genericParams: enm.genericParameterClause,
                    genericWhere: enm.genericWhereClause
                ),
                memberBlock: enm.memberBlock,
                node: Syntax(enm),
                context: context
            )
        }
        if let act = decl.as(ActorDeclSyntax.self) {
            return makeHeader(
                name: act.name.text,
                parentPrefix: parentPrefix,
                kind: .actorDecl,
                modifiers: act.modifiers,
                clauses: TypeSignatureClauses(
                    inheritance: act.inheritanceClause,
                    genericParams: act.genericParameterClause,
                    genericWhere: act.genericWhereClause
                ),
                memberBlock: act.memberBlock,
                node: Syntax(act),
                context: context
            )
        }
        if let proto = decl.as(ProtocolDeclSyntax.self) {
            return makeHeader(
                name: proto.name.text,
                parentPrefix: parentPrefix,
                kind: .protocolDecl,
                modifiers: proto.modifiers,
                clauses: TypeSignatureClauses(
                    inheritance: proto.inheritanceClause,
                    genericParams: nil,
                    genericWhere: proto.genericWhereClause
                ),
                memberBlock: proto.memberBlock,
                node: Syntax(proto),
                context: context
            )
        }
        return makeExtension(from: decl, context: context)
    }

    private static func makeExtension(
        from decl: DeclSyntax,
        context: ExtractionContext
    ) -> TypeHeader? {
        guard let ext = decl.as(ExtensionDeclSyntax.self) else { return nil }
        return TypeHeader(
            qualifiedName: normalizedExtendedTypeName(ext.extendedType),
            kind: .structDecl,
            isExtension: true,
            access: SyntaxHelpers.accessLevel(from: ext.modifiers),
            span: SyntaxHelpers.span(for: ext, context: context),
            clauses: TypeSignatureClauses(
                inheritance: ext.inheritanceClause,
                genericParams: nil,
                genericWhere: ext.genericWhereClause
            ),
            memberBlock: ext.memberBlock
        )
    }

    private static func makeHeader(
        name: String,
        parentPrefix: String?,
        kind: TypeKind,
        modifiers: DeclModifierListSyntax,
        clauses: TypeSignatureClauses,
        memberBlock: MemberBlockSyntax,
        node: Syntax,
        context: ExtractionContext
    ) -> TypeHeader {
        let normalized = SyntaxHelpers.normalizedIdentifier(name)
        let qualified = parentPrefix.map { "\($0).\(normalized)" } ?? normalized
        return TypeHeader(
            qualifiedName: qualified,
            kind: kind,
            isExtension: false,
            access: SyntaxHelpers.accessLevel(from: modifiers),
            span: SyntaxHelpers.span(for: node, context: context),
            clauses: clauses,
            memberBlock: memberBlock
        )
    }

    private static func normalizedExtendedTypeName(_ typeSyntax: TypeSyntax) -> String {
        if let ident = typeSyntax.as(IdentifierTypeSyntax.self) {
            return SyntaxHelpers.normalizedIdentifier(ident.name.text)
        }
        if let member = typeSyntax.as(MemberTypeSyntax.self) {
            let base = normalizedExtendedTypeName(member.baseType)
            return "\(base).\(SyntaxHelpers.normalizedIdentifier(member.name.text))"
        }
        return typeSyntax.trimmedDescription
    }
}

enum DeclarationExtractor {
    static let functionTypeSentinel = TypeAliasPathResolver.functionTypeSentinel

    static func extract(tree: SourceFileSyntax, context: ExtractionContext) -> FileFacts {
        let prepass = FileTypePrepass.collect(from: tree, context: context)
        let enrichedContext = ExtractionContext(
            path: context.path,
            module: context.module,
            converter: context.converter,
            effectiveLOC: context.effectiveLOC,
            typeAliases: prepass.typeAliases,
            sameTypePropertiesByType: prepass.sameTypePropertiesByType
        )
        var accumulator = DeclarationAccumulator()
        extractStatements(tree.statements, context: enrichedContext, accumulator: &accumulator)
        let refs = FileReferenceScanner.scan(tree: tree)
        return FileFacts(
            path: context.path,
            module: context.module,
            typeFragments: accumulator.typeFragments,
            freeFunctions: accumulator.freeFunctions,
            globals: accumulator.globals,
            references: FileReferenceFacts(
                mutatedIdentifiers: refs.mutatedIdentifiers,
                mutatedQualifiedMembers: refs.mutatedQualifiedMembers,
                referencedMemberNames: refs.referencedMemberNames,
                referencedPropertyNames: refs.referencedPropertyNames,
                typeQualifiedCalls: refs.typeQualifiedCalls,
                referencedMemberSites: refs.referencedMemberSites,
                typeQualifiedCallSites: refs.typeQualifiedCallSites,
                staticMutationSites: refs.staticMutationSites
            ),
            typeAliasTargets: accumulator.typeAliasTargets,
            privateTypeAliasTargets: accumulator.privateTypeAliasTargets
        )
    }


    static func isStoredBinding(_ binding: PatternBindingSyntax) -> Bool {
        guard let accessorBlock = binding.accessorBlock else { return true }
        switch accessorBlock.accessors {
        case .getter:
            return false
        case .accessors(let list):
            return list.allSatisfy { accessor in
                let kind = accessor.accessorSpecifier.tokenKind
                return kind == .keyword(.willSet) || kind == .keyword(.didSet)
            }
        }
    }

    private static func extractStatements(
        _ statements: CodeBlockItemListSyntax,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        for item in statements {
            guard case .decl(let decl) = item.item else { continue }
            extractTopLevelDecl(decl, context: context, accumulator: &accumulator)
        }
    }

    private static func extractTopLevelDecl(
        _ decl: DeclSyntax,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        if let header = TypeHeaderFactory.make(from: decl, parentPrefix: nil, context: context) {
            TypeFragmentBuilder.build(header: header, context: context, accumulator: &accumulator)
            return
        }
        if let fn = decl.as(FunctionDeclSyntax.self) {
            let (facts, _) = CallableExtractor.extractFunction(
                fn,
                ownerKey: nil,
                defaultAccess: .internal,
                context: context
            )
            accumulator.freeFunctions.append(facts)
            let paramShadows = Set(facts.signature.parameters.filter { !$0.isWildcard }.map(\.name))
            NestedDeclarationExtractor.extract(
                from: fn.body?.statements,
                enclosingShadows: paramShadows,
                context: context,
                accumulator: &accumulator
            )
            return
        }
        if let variable = decl.as(VariableDeclSyntax.self) {
            collectTopLevelGlobals(variable, context: context, accumulator: &accumulator)
            return
        }
        if let alias = decl.as(TypeAliasDeclSyntax.self) {
            TypeAliasExtractor.recordTypeAlias(alias, ownerKey: nil, accumulator: &accumulator)
            return
        }
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            extractTopLevelIfConfig(ifConfig, context: context, accumulator: &accumulator)
        }
    }

    private static func extractTopLevelIfConfig(
        _ ifConfig: IfConfigDeclSyntax,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        for clause in ifConfig.clauses {
            switch clause.elements {
            case .statements(let stmts):
                extractStatements(stmts, context: context, accumulator: &accumulator)
            case .decls(let decls):
                for item in decls {
                    extractTopLevelDecl(item.decl, context: context, accumulator: &accumulator)
                }
            default:
                break
            }
        }
    }

    private static func collectTopLevelGlobals(
        _ variable: VariableDeclSyntax,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        let isMutable = variable.bindingSpecifier.tokenKind == .keyword(.var)
        for binding in variable.bindings {
            if isMutable && isStoredBinding(binding) {
                for (name, line) in PatternNameExtractor.names(from: binding.pattern, converter: context.converter) {
                    accumulator.globals.append(
                        GlobalVarFacts(name: name, ownerType: nil, line: line, isStatic: false)
                    )
                }
            }
            if let initializer = binding.initializer?.value {
                NestedDeclarationExtractor.extract(
                    from: Syntax(initializer),
                    context: context,
                    accumulator: &accumulator
                )
            }
            if let accessorBlock = binding.accessorBlock {
                NestedDeclarationExtractor.extract(
                    from: accessorBlock,
                    context: context,
                    accumulator: &accumulator
                )
            }
        }
    }
}

struct TypeMemberAccumulator {
    var fields: [FieldFacts] = []
    var methods: [FunctionFacts] = []
    var propertyAccessors: [FunctionFacts] = []
    var subscriptAccessLevels: [AccessLevel] = []
    var readMemberNames: Set<String> = []
    var calledMemberNames: Set<String> = []
    var initializerReferences = TypeMemberReferences()
}

private struct FileTypePrepassResult {
    var typeAliases: [String: String] = [:]
    var sameTypePropertiesByType: [String: Set<String>] = [:]
}

private enum FileTypePrepass {
    static func collect(from tree: SourceFileSyntax, context: ExtractionContext) -> FileTypePrepassResult {
        var result = FileTypePrepassResult()
        collectAliases(in: tree.statements, parentPrefix: nil, context: context, into: &result.typeAliases)
        collectProperties(
            in: tree.statements,
            parentPrefix: nil,
            aliases: result.typeAliases,
            context: context,
            into: &result.sameTypePropertiesByType
        )
        return result
    }

    static func collectLocalAliases(
        from members: MemberBlockItemListSyntax,
        parentPrefix: String,
        context: ExtractionContext
    ) -> [String: String] {
        var aliases: [String: String] = [:]
        for member in members {
            collectAliasesFromDecl(member.decl, parentPrefix: parentPrefix, context: context, into: &aliases)
        }
        return aliases
    }

    private static func collectAliases(
        in statements: CodeBlockItemListSyntax,
        parentPrefix: String?,
        context: ExtractionContext,
        into aliases: inout [String: String]
    ) {
        for item in statements {
            guard case .decl(let decl) = item.item else { continue }
            collectAliasesFromDecl(decl, parentPrefix: parentPrefix, context: context, into: &aliases)
        }
    }

    private static func collectAliasesFromDecl(
        _ decl: DeclSyntax,
        parentPrefix: String?,
        context: ExtractionContext,
        into aliases: inout [String: String]
    ) {
        if let alias = decl.as(TypeAliasDeclSyntax.self),
           let rawTarget = TypeAliasExtractor.typeAliasTarget(from: alias.initializer.value) {
            let target = TypeAliasPathResolver.qualifySelfTarget(rawTarget, ownerType: parentPrefix)
            let name = SyntaxHelpers.normalizedIdentifier(alias.name.text)
            let key = parentPrefix.map { "\($0).\(name)" } ?? name
            aliases[key] = target
            return
        }
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            collectAliasesFromIfConfig(ifConfig, parentPrefix: parentPrefix, context: context, into: &aliases)
            return
        }
        guard let header = TypeHeaderFactory.make(from: decl, parentPrefix: parentPrefix, context: context) else {
            return
        }
        for member in header.memberBlock.members {
            collectAliasesFromDecl(member.decl, parentPrefix: header.qualifiedName, context: context, into: &aliases)
        }
    }

    private static func collectAliasesFromIfConfig(
        _ ifConfig: IfConfigDeclSyntax,
        parentPrefix: String?,
        context: ExtractionContext,
        into aliases: inout [String: String]
    ) {
        for clause in ifConfig.clauses {
            switch clause.elements {
            case .statements(let stmts):
                collectAliases(in: stmts, parentPrefix: parentPrefix, context: context, into: &aliases)
            case .decls(let decls):
                for member in decls {
                    collectAliasesFromDecl(member.decl, parentPrefix: parentPrefix, context: context, into: &aliases)
                }
            default:
                break
            }
        }
    }

    private static func collectProperties(
        in statements: CodeBlockItemListSyntax,
        parentPrefix: String?,
        aliases: [String: String],
        context: ExtractionContext,
        into properties: inout [String: Set<String>]
    ) {
        for item in statements {
            guard case .decl(let decl) = item.item else { continue }
            collectPropertiesFromDecl(
                decl,
                parentPrefix: parentPrefix,
                aliases: aliases,
                context: context,
                into: &properties
            )
        }
    }

    private static func collectPropertiesFromDecl(
        _ decl: DeclSyntax,
        parentPrefix: String?,
        aliases: [String: String],
        context: ExtractionContext,
        into properties: inout [String: Set<String>]
    ) {
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            for clause in ifConfig.clauses {
                switch clause.elements {
                case .statements(let stmts):
                    collectProperties(in: stmts, parentPrefix: parentPrefix, aliases: aliases, context: context, into: &properties)
                case .decls(let decls):
                    for member in decls {
                        collectPropertiesFromDecl(member.decl, parentPrefix: parentPrefix, aliases: aliases, context: context, into: &properties)
                    }
                default:
                    break
                }
            }
            return
        }
        guard let header = TypeHeaderFactory.make(from: decl, parentPrefix: parentPrefix, context: context) else {
            return
        }
        let found = SameTypeMemberCollector.collect(
            from: header.memberBlock.members,
            ownerType: header.qualifiedName,
            typeAliases: aliases,
            converter: context.converter
        )
        properties[header.qualifiedName, default: []].formUnion(found)
        for member in header.memberBlock.members {
            collectPropertiesFromDecl(
                member.decl,
                parentPrefix: header.qualifiedName,
                aliases: aliases,
                context: context,
                into: &properties
            )
        }
    }
}

private enum SameTypeMemberCollector {
    static func collect(
        from members: MemberBlockItemListSyntax,
        ownerType: String,
        typeAliases: [String: String] = [:],
        converter: SourceLocationConverter
    ) -> Set<String> {
        var result: Set<String> = []
        collectMembers(members, ownerType: ownerType, typeAliases: typeAliases, converter: converter, into: &result)
        return result
    }

    private static func collectMembers(
        _ members: MemberBlockItemListSyntax,
        ownerType: String,
        typeAliases: [String: String],
        converter: SourceLocationConverter,
        into result: inout Set<String>
    ) {
        for item in members {
            if let variable = item.decl.as(VariableDeclSyntax.self) {
                collectVariable(variable, ownerType: ownerType, typeAliases: typeAliases, converter: converter, into: &result)
            } else if let ifConfig = item.decl.as(IfConfigDeclSyntax.self) {
                for clause in ifConfig.clauses {
                    if case .decls(let nested) = clause.elements {
                        collectMembers(nested, ownerType: ownerType, typeAliases: typeAliases, converter: converter, into: &result)
                    }
                }
            }
        }
    }

    private static func collectVariable(
        _ variable: VariableDeclSyntax,
        ownerType: String,
        typeAliases: [String: String],
        converter: SourceLocationConverter,
        into result: inout Set<String>
    ) {
        for binding in variable.bindings {
            let matchesType = SameTypeInstanceTracker.matchesOwnerType(
                binding.typeAnnotation?.type,
                ownerType: ownerType,
                typeAliases: typeAliases
            )
            let matchesInit = binding.initializer.map {
                SameTypeInstanceTracker.isSameTypeInitializer(
                    $0.value,
                    ownerType: ownerType,
                    typeAliases: typeAliases
                )
            } ?? false
            guard matchesType || matchesInit else { continue }
            for (name, _) in PatternNameExtractor.names(from: binding.pattern, converter: converter) {
                result.insert(name)
            }
        }
    }
}

enum TypeFragmentBuilder {
    private struct MemberScope {
        let ownerKey: TypeKey
        let defaultAccess: AccessLevel
        let genericParams: Set<String>
        let sameTypeMemberNames: Set<String>
        let effectiveTypeAliases: [String: String]
        let localScopeID: String?
        let localTypeScope: LocalTypeScope?
    }

    static func build(
        header: TypeHeader,
        enclosingGenericParams: Set<String> = [],
        enclosingLocalAliases: [String: String] = [:],
        enclosingPrivateFile: String? = nil,
        localScopeID: String? = nil,
        localTypeScope: LocalTypeScope? = nil,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        let privateFile = localScopeID
            ?? enclosingPrivateFile
            ?? ((!header.isExtension && header.access.isPrivateSurface) ? context.path : nil)
        let key = TypeKey(
            module: context.module,
            qualifiedName: header.qualifiedName,
            privateFile: privateFile
        )
        let inherited = CouplingScanner.collectInheritedNames(from: header.clauses.inheritance)
        let synthesized = CouplingScanner.conformsToSynthesizedProtocol(inherited)
        let genericParameterNames = enclosingGenericParams.union(
            CouplingScanner.collectGenericParamNames(from: header.clauses.genericParams)
        )
        let shortName = header.qualifiedName.split(separator: ".").last.map(String.init) ?? header.qualifiedName
        let coupled = CouplingScanner.scanTypeCoupling(
            members: header.memberBlock,
            inheritance: header.clauses.inheritance,
            genericParams: header.clauses.genericParams,
            genericWhere: header.clauses.genericWhere,
            enclosingGenericParams: enclosingGenericParams,
            excluding: [header.qualifiedName, shortName]
        )
        let defaultAccess = defaultMemberAccess(for: header)
        let effectiveTypeAliases = resolvedEffectiveAliases(
            for: header,
            localTypeScope: localTypeScope,
            enclosingLocalAliases: enclosingLocalAliases,
            context: context
        )
        let sameTypeMemberNames: Set<String>
        if localTypeScope == nil {
            sameTypeMemberNames = context.sameTypePropertiesByType[header.qualifiedName] ?? []
        } else {
            sameTypeMemberNames = SameTypeMemberCollector.collect(
                from: header.memberBlock.members,
                ownerType: header.qualifiedName,
                typeAliases: effectiveTypeAliases,
                converter: context.converter
            )
        }
        let scope = MemberScope(
            ownerKey: key,
            defaultAccess: defaultAccess,
            genericParams: genericParameterNames,
            sameTypeMemberNames: sameTypeMemberNames,
            effectiveTypeAliases: effectiveTypeAliases,
            localScopeID: localScopeID,
            localTypeScope: localTypeScope
        )

        var members = TypeMemberAccumulator()
        processMemberList(
            header.memberBlock.members,
            scope: scope,
            context: context,
            members: &members,
            accumulator: &accumulator
        )

        let fragment = TypeFragment(
            key: key,
            name: header.qualifiedName,
            kind: header.kind,
            isExtension: header.isExtension,
            access: header.access,
            span: header.span,
            members: TypeMembers(
                fields: members.fields,
                methods: members.methods,
                propertyAccessors: members.propertyAccessors,
                subscriptAccessLevels: members.subscriptAccessLevels,
                coupledTypes: coupled,
                inheritedTypes: inherited,
                genericParameterNames: genericParameterNames,
                conformsToSynthesizedProtocol: synthesized,
                references: TypeReferenceSummary(
                    readMemberNames: members.readMemberNames,
                    calledMemberNames: members.calledMemberNames,
                    initializerReferences: members.initializerReferences,
                    localTypeScope: localTypeScope,
                    declarationRangesByFile: [context.path: [header.memberByteRange]]
                )
            )
        )
        accumulator.typeFragments.append(fragment)
    }

    private static func defaultMemberAccess(for header: TypeHeader) -> AccessLevel {
        guard header.isExtension else { return .internal }
        return header.access == .private ? .fileprivate : header.access
    }

    private static func resolvedEffectiveAliases(
        for header: TypeHeader,
        localTypeScope: LocalTypeScope?,
        enclosingLocalAliases: [String: String],
        context: ExtractionContext
    ) -> [String: String] {
        guard localTypeScope != nil else {
            return context.typeAliases
        }
        var combined = enclosingLocalAliases.isEmpty ? context.typeAliases : enclosingLocalAliases
        let own = FileTypePrepass.collectLocalAliases(
            from: header.memberBlock.members,
            parentPrefix: header.qualifiedName,
            context: context
        )
        for (key, target) in own {
            combined[key] = target
        }
        return combined
    }

    private static func processMemberList(
        _ list: MemberBlockItemListSyntax,
        scope: MemberScope,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator,
        accumulator: inout DeclarationAccumulator
    ) {
        for item in list {
            processMember(
                item.decl,
                scope: scope,
                context: context,
                members: &members,
                accumulator: &accumulator
            )
        }
    }

    private static func processMember(
        _ decl: DeclSyntax,
        scope: MemberScope,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator,
        accumulator: inout DeclarationAccumulator
    ) {
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            for clause in ifConfig.clauses {
                if case .decls(let nested) = clause.elements {
                    processMemberList(
                        nested,
                        scope: scope,
                        context: context,
                        members: &members,
                        accumulator: &accumulator
                    )
                }
            }
            return
        }
        if let nested = TypeHeaderFactory.make(
            from: decl,
            parentPrefix: scope.ownerKey.qualifiedName,
            context: context
        ) {
            buildNestedType(
                nested,
                from: decl,
                scope: scope,
                context: context,
                accumulator: &accumulator
            )
            return
        }
        if let variable = decl.as(VariableDeclSyntax.self) {
            PropertyMemberExtractor.extract(
                variable,
                ownerKey: scope.ownerKey,
                defaultAccess: scope.defaultAccess,
                sameTypeMemberNames: scope.sameTypeMemberNames,
                effectiveTypeAliases: scope.effectiveTypeAliases,
                localScope: scope.localTypeScope,
                context: context,
                members: &members,
                accumulator: &accumulator
            )
            return
        }
        if let alias = decl.as(TypeAliasDeclSyntax.self) {
            recordTypeAliasIfNonLocal(alias, scope: scope, accumulator: &accumulator)
            return
        }
        extractCallableMember(
            decl,
            scope: scope,
            context: context,
            members: &members,
            accumulator: &accumulator
        )
    }

    private static func buildNestedType(
        _ nested: TypeHeader,
        from decl: DeclSyntax,
        scope: MemberScope,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        let nestedLocalScope: LocalTypeScope? = scope.localTypeScope.map { parentScope in
            let start = decl.positionAfterSkippingLeadingTrivia.utf8Offset
            let end = decl.endPositionBeforeTrailingTrivia.utf8Offset
            return LocalTypeScope(
                declarationRange: start..<max(start, end),
                enclosingBlockRange: parentScope.enclosingBlockRange,
                shadowRange: parentScope.shadowRange,
                excludedSiblingRanges: parentScope.excludedSiblingRanges
            )
        }
        build(
            header: nested,
            enclosingGenericParams: scope.genericParams,
            enclosingLocalAliases: scope.localTypeScope != nil ? scope.effectiveTypeAliases : [:],
            enclosingPrivateFile: scope.localTypeScope == nil ? scope.ownerKey.privateFile : nil,
            localScopeID: scope.localScopeID,
            localTypeScope: nestedLocalScope,
            context: context,
            accumulator: &accumulator
        )
    }

    private static func recordTypeAliasIfNonLocal(
        _ alias: TypeAliasDeclSyntax,
        scope: MemberScope,
        accumulator: inout DeclarationAccumulator
    ) {
        guard scope.localTypeScope == nil else { return }
        TypeAliasExtractor.recordTypeAlias(
            alias,
            ownerKey: scope.ownerKey,
            defaultAccess: scope.defaultAccess,
            accumulator: &accumulator
        )
    }

    private static func extractCallableMember(
        _ decl: DeclSyntax,
        scope: MemberScope,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator,
        accumulator: inout DeclarationAccumulator
    ) {
        let ownerKey = scope.ownerKey
        let defaultAccess = scope.defaultAccess
        let sameTypeMembers = scope.sameTypeMemberNames
        let effectiveAliases = scope.effectiveTypeAliases
        if let sub = decl.as(SubscriptDeclSyntax.self) {
            extractSubscriptMember(sub, scope: scope, context: context, members: &members, accumulator: &accumulator)
            return
        }

        let extracted: (FunctionFacts, UsageScanResult)?
        if let fn = decl.as(FunctionDeclSyntax.self) {
            extracted = CallableExtractor.extractFunction(
                fn,
                ownerKey: ownerKey,
                defaultAccess: defaultAccess,
                sameTypeMemberNames: sameTypeMembers,
                effectiveTypeAliases: effectiveAliases,
                context: context
            )
            let shadows = Set(extracted?.0.signature.parameters.filter { !$0.isWildcard }.map(\.name) ?? [])
            NestedDeclarationExtractor.extract(
                from: fn.body?.statements,
                enclosingOwnerKey: ownerKey,
                enclosingShadows: shadows,
                context: context,
                accumulator: &accumulator
            )
        } else if let initializer = decl.as(InitializerDeclSyntax.self) {
            extracted = CallableExtractor.extractInitializer(
                initializer,
                ownerKey: ownerKey,
                defaultAccess: defaultAccess,
                sameTypeMemberNames: sameTypeMembers,
                effectiveTypeAliases: effectiveAliases,
                context: context
            )
            let shadows = Set(extracted?.0.signature.parameters.filter { !$0.isWildcard }.map(\.name) ?? [])
            NestedDeclarationExtractor.extract(
                from: initializer.body?.statements,
                enclosingOwnerKey: ownerKey,
                enclosingShadows: shadows,
                context: context,
                accumulator: &accumulator
            )
        } else if let deinitializer = decl.as(DeinitializerDeclSyntax.self) {
            extracted = CallableExtractor.extractDeinitializer(
                deinitializer,
                ownerKey: ownerKey,
                sameTypeMemberNames: sameTypeMembers,
                effectiveTypeAliases: effectiveAliases,
                context: context
            )
            NestedDeclarationExtractor.extract(
                from: deinitializer.body?.statements,
                enclosingOwnerKey: ownerKey,
                context: context,
                accumulator: &accumulator
            )
        } else {
            extracted = nil
        }

        if let (facts, usageResult) = extracted {
            members.methods.append(facts)
            members.readMemberNames.formUnion(usageResult.readMemberNames)
            members.calledMemberNames.formUnion(usageResult.calledMemberNames)
        }
    }

    private static func extractSubscriptMember(
        _ sub: SubscriptDeclSyntax,
        scope: MemberScope,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator,
        accumulator: inout DeclarationAccumulator
    ) {
        let access = SyntaxHelpers.accessLevel(from: sub.modifiers, defaultAccess: scope.defaultAccess)
        members.subscriptAccessLevels.append(access)
        let results = CallableExtractor.extractSubscript(
            sub,
            ownerKey: scope.ownerKey,
            defaultAccess: scope.defaultAccess,
            sameTypeMemberNames: scope.sameTypeMemberNames,
            effectiveTypeAliases: scope.effectiveTypeAliases,
            context: context
        )
        for (facts, usageResult) in results {
            members.propertyAccessors.append(facts)
            members.readMemberNames.formUnion(usageResult.readMemberNames)
            members.calledMemberNames.formUnion(usageResult.calledMemberNames)
        }
        let subShadows = Set(
            SyntaxHelpers.parameters(
                from: sub.parameterClause,
                converter: context.converter,
                ownerType: scope.ownerKey.qualifiedName,
                typeAliases: scope.effectiveTypeAliases
            )
                .filter { !$0.isWildcard }
                .map(\.name)
        )
        NestedDeclarationExtractor.extract(
            from: sub.accessorBlock,
            enclosingOwnerKey: scope.ownerKey,
            enclosingShadows: subShadows,
            context: context,
            accumulator: &accumulator
        )
    }
}

private enum PropertyMemberExtractor {
    static func extract(
        _ variable: VariableDeclSyntax,
        ownerKey: TypeKey,
        defaultAccess: AccessLevel,
        sameTypeMemberNames: Set<String>,
        effectiveTypeAliases: [String: String],
        localScope: LocalTypeScope?,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator,
        accumulator: inout DeclarationAccumulator
    ) {
        let isMutable = variable.bindingSpecifier.tokenKind == .keyword(.var)
        let isStatic = SyntaxHelpers.isStatic(variable.modifiers)
        let isOverride = SyntaxHelpers.isOverride(variable.modifiers)
        let hasPropertyWrapper = PropertyWrapperAttributeScanner.hasPropertyWrapperAttribute(variable.attributes)
        let access = SyntaxHelpers.accessLevel(from: variable.modifiers, defaultAccess: defaultAccess)

        for binding in variable.bindings {
            let isStored = DeclarationExtractor.isStoredBinding(binding)
            let isCallable = TypeAliasExtractor.isCallableBinding(binding)
            let typeName = ReceiverTypeExtractor.fieldType(binding)
            let flags = FieldFlags.make(
                isStatic: isStatic,
                isMutable: isMutable,
                isStored: isStored,
                isCallable: isCallable,
                hasPropertyWrapper: hasPropertyWrapper
            )
            let names = PatternNameExtractor.names(from: binding.pattern, converter: context.converter)
            for (name, line) in names {
                members.fields.append(
                    FieldFacts(
                        name: name,
                        line: line,
                        access: access,
                        flags: flags,
                        file: context.path,
                        typeName: typeName
                    )
                )
                if isStatic && isMutable && isStored {
                    accumulator.globals.append(
                        GlobalVarFacts(
                            name: name,
                            ownerType: ownerKey.qualifiedName,
                            line: line,
                            isStatic: true,
                            ownerKey: ownerKey,
                            localScope: localScope
                        )
                    )
                }
            }
            scanPropertyBinding(
                binding,
                propertyNames: names.map(\.0),
                ownerKey: ownerKey,
                sameTypeMemberNames: sameTypeMemberNames,
                effectiveTypeAliases: effectiveTypeAliases,
                signature: FunctionSignatureFacts(
                    access: access,
                    isStatic: isStatic,
                    isOverride: isOverride,
                    hasBody: true,
                    returnCount: 0,
                    parameters: []
                ),
                context: context,
                members: &members,
                accumulator: &accumulator
            )
        }
    }

    private static func scanPropertyBinding(
        _ binding: PatternBindingSyntax,
        propertyNames: [String],
        ownerKey: TypeKey,
        sameTypeMemberNames: Set<String>,
        effectiveTypeAliases: [String: String],
        signature: FunctionSignatureFacts,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator,
        accumulator: inout DeclarationAccumulator
    ) {
        let propertyName = propertyNames.first ?? "_"
        if let initializer = binding.initializer?.value {
            var state = UsageScopeState(
                owner: UsageOwnerContext(
                    ownerType: ownerKey.qualifiedName,
                    isStaticContext: signature.isStatic || !SyntaxHelpers.isLazy(binding),
                    sameTypeMemberNames: sameTypeMemberNames,
                    typeAliases: effectiveTypeAliases
                ),
                parameters: [],
                converter: context.converter
            )
            UsageExprScanner.scanRead(initializer, state: &state)
            let refs = state.memberReferences()
            members.readMemberNames.formUnion(refs.readMemberNames)
            members.calledMemberNames.formUnion(refs.calledMemberNames)
            members.initializerReferences = members.initializerReferences.merging(refs)
            NestedDeclarationExtractor.extract(
                from: Syntax(initializer),
                enclosingOwnerKey: ownerKey,
                enclosingShadows: Set(propertyNames),
                context: context,
                accumulator: &accumulator
            )
        }
        if let accessorBlock = binding.accessorBlock, CallableFinalizer.hasAccessorBody(accessorBlock) {
            let descriptor = CallableDescriptor(
                name: propertyName,
                ownerKey: ownerKey,
                kind: .accessor,
                span: SyntaxHelpers.span(for: binding, context: context),
                signature: signature,
                recursionName: nil,
                sameTypeMemberNames: sameTypeMemberNames,
                effectiveTypeAliases: effectiveTypeAliases
            )
            let results = CallableFinalizer.finalizeAccessors(
                descriptor: descriptor,
                accessorBlock: accessorBlock,
                context: context
            )
            for (facts, usageResult) in results {
                members.propertyAccessors.append(facts)
                members.readMemberNames.formUnion(usageResult.readMemberNames)
                members.calledMemberNames.formUnion(usageResult.calledMemberNames)
            }
            NestedDeclarationExtractor.extract(
                from: accessorBlock,
                enclosingOwnerKey: ownerKey,
                enclosingShadows: Set(propertyNames),
                context: context,
                accumulator: &accumulator
            )
        }
    }
}

struct CallableDescriptor {
    let name: String
    let ownerType: String?
    let ownerKey: TypeKey?
    let kind: CallableKind
    let span: SourceSpan
    let byteOffsetRange: Range<Int>?
    let signature: FunctionSignatureFacts
    let recursionName: String?
    let sameTypeMemberNames: Set<String>
    let effectiveTypeAliases: [String: String]

    init(
        name: String,
        ownerKey: TypeKey?,
        kind: CallableKind,
        span: SourceSpan,
        byteOffsetRange: Range<Int>? = nil,
        signature: FunctionSignatureFacts,
        recursionName: String?,
        sameTypeMemberNames: Set<String> = [],
        effectiveTypeAliases: [String: String] = [:]
    ) {
        self.name = name
        self.ownerKey = ownerKey
        self.ownerType = kind == .function ? nil : ownerKey?.qualifiedName
        self.kind = kind
        self.span = span
        self.byteOffsetRange = byteOffsetRange
        self.signature = signature
        self.recursionName = recursionName
        self.sameTypeMemberNames = sameTypeMemberNames
        self.effectiveTypeAliases = effectiveTypeAliases
    }
}

enum CallableExtractor {
    static func extractFunction(
        _ decl: FunctionDeclSyntax,
        ownerKey: TypeKey?,
        defaultAccess: AccessLevel,
        sameTypeMemberNames: Set<String> = [],
        effectiveTypeAliases: [String: String]? = nil,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        let aliases = effectiveTypeAliases ?? context.typeAliases
        let name = SyntaxHelpers.normalizedIdentifier(decl.name.text)
        let params = SyntaxHelpers.parameters(
            from: decl.signature.parameterClause,
            converter: context.converter,
            ownerType: ownerKey?.qualifiedName,
            typeAliases: aliases
        )
        let signature = FunctionSignatureFacts(
            access: SyntaxHelpers.accessLevel(from: decl.modifiers, defaultAccess: defaultAccess),
            isStatic: SyntaxHelpers.isStatic(decl.modifiers),
            isOverride: SyntaxHelpers.isOverride(decl.modifiers),
            hasBody: decl.body != nil,
            returnCount: SyntaxHelpers.returnCount(from: decl.signature.returnClause),
            parameters: params
        )
        let descriptor = CallableDescriptor(
            name: name,
            ownerKey: ownerKey,
            kind: ownerKey == nil ? .function : .method,
            span: SyntaxHelpers.span(for: decl, context: context),
            byteOffsetRange: offsetRange(of: decl),
            signature: signature,
            recursionName: name,
            sameTypeMemberNames: sameTypeMemberNames,
            effectiveTypeAliases: aliases
        )
        return CallableFinalizer.finalize(descriptor: descriptor, statements: decl.body?.statements, context: context)
    }

    static func extractNestedFunction(
        _ decl: FunctionDeclSyntax,
        enclosingOwnerKey: TypeKey?,
        outerShadows: Set<String>,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        let name = SyntaxHelpers.normalizedIdentifier(decl.name.text)
        let params = SyntaxHelpers.parameters(
            from: decl.signature.parameterClause,
            converter: context.converter,
            ownerType: enclosingOwnerKey?.qualifiedName,
            typeAliases: context.typeAliases
        )
        let signature = FunctionSignatureFacts(
            access: .private,
            isStatic: false,
            isOverride: false,
            hasBody: decl.body != nil,
            returnCount: SyntaxHelpers.returnCount(from: decl.signature.returnClause),
            parameters: params
        )
        let descriptor = CallableDescriptor(
            name: name,
            ownerKey: enclosingOwnerKey,
            kind: .function,
            span: SyntaxHelpers.span(for: decl, context: context),
            byteOffsetRange: offsetRange(of: decl),
            signature: signature,
            recursionName: name,
            effectiveTypeAliases: context.typeAliases
        )
        return CallableFinalizer.finalize(
            descriptor: descriptor,
            statements: decl.body?.statements,
            outerShadows: outerShadows,
            context: context
        )
    }

    private static func offsetRange(of node: some SyntaxProtocol) -> Range<Int> {
        let start = node.positionAfterSkippingLeadingTrivia.utf8Offset
        let end = max(start, node.endPositionBeforeTrailingTrivia.utf8Offset)
        return start..<end
    }

    static func extractInitializer(
        _ decl: InitializerDeclSyntax,
        ownerKey: TypeKey,
        defaultAccess: AccessLevel,
        sameTypeMemberNames: Set<String> = [],
        effectiveTypeAliases: [String: String]? = nil,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        let aliases = effectiveTypeAliases ?? context.typeAliases
        let params = SyntaxHelpers.parameters(
            from: decl.signature.parameterClause,
            converter: context.converter,
            ownerType: ownerKey.qualifiedName,
            typeAliases: aliases
        )
        let signature = FunctionSignatureFacts(
            access: SyntaxHelpers.accessLevel(from: decl.modifiers, defaultAccess: defaultAccess),
            isStatic: false,
            isOverride: SyntaxHelpers.isOverride(decl.modifiers),
            hasBody: decl.body != nil,
            returnCount: 0,
            parameters: params
        )
        let descriptor = CallableDescriptor(
            name: "init",
            ownerKey: ownerKey,
            kind: .initializer,
            span: SyntaxHelpers.span(for: decl, context: context),
            signature: signature,
            recursionName: nil,
            sameTypeMemberNames: sameTypeMemberNames,
            effectiveTypeAliases: aliases
        )
        return CallableFinalizer.finalize(descriptor: descriptor, statements: decl.body?.statements, context: context)
    }

    static func extractDeinitializer(
        _ decl: DeinitializerDeclSyntax,
        ownerKey: TypeKey,
        sameTypeMemberNames: Set<String> = [],
        effectiveTypeAliases: [String: String]? = nil,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        let aliases = effectiveTypeAliases ?? context.typeAliases
        let signature = FunctionSignatureFacts(
            access: .internal,
            isStatic: false,
            isOverride: false,
            hasBody: decl.body != nil,
            returnCount: 0,
            parameters: []
        )
        let descriptor = CallableDescriptor(
            name: "deinit",
            ownerKey: ownerKey,
            kind: .deinitializer,
            span: SyntaxHelpers.span(for: decl, context: context),
            signature: signature,
            recursionName: nil,
            sameTypeMemberNames: sameTypeMemberNames,
            effectiveTypeAliases: aliases
        )
        return CallableFinalizer.finalize(descriptor: descriptor, statements: decl.body?.statements, context: context)
    }

    static func extractSubscript(
        _ decl: SubscriptDeclSyntax,
        ownerKey: TypeKey,
        defaultAccess: AccessLevel,
        sameTypeMemberNames: Set<String> = [],
        effectiveTypeAliases: [String: String]? = nil,
        context: ExtractionContext
    ) -> [(FunctionFacts, UsageScanResult)] {
        let aliases = effectiveTypeAliases ?? context.typeAliases
        let params = SyntaxHelpers.parameters(
            from: decl.parameterClause,
            converter: context.converter,
            ownerType: ownerKey.qualifiedName,
            typeAliases: aliases
        )
        let signature = FunctionSignatureFacts(
            access: SyntaxHelpers.accessLevel(from: decl.modifiers, defaultAccess: defaultAccess),
            isStatic: SyntaxHelpers.isStatic(decl.modifiers),
            isOverride: SyntaxHelpers.isOverride(decl.modifiers),
            hasBody: CallableFinalizer.hasAccessorBody(decl.accessorBlock),
            returnCount: SyntaxHelpers.returnCount(from: decl.returnClause),
            parameters: params
        )
        let descriptor = CallableDescriptor(
            name: "subscript",
            ownerKey: ownerKey,
            kind: .subscriptDecl,
            span: SyntaxHelpers.span(for: decl, context: context),
            signature: signature,
            recursionName: nil,
            sameTypeMemberNames: sameTypeMemberNames,
            effectiveTypeAliases: aliases
        )
        return CallableFinalizer.finalizeAccessors(
            descriptor: descriptor,
            accessorBlock: decl.accessorBlock,
            context: context
        )
    }
}

enum CallableFinalizer {
    private struct RawAccessorScan {
        let accessor: AccessorDeclSyntax
        let controlFlow: ControlFlowResult
        let usageResult: UsageScanResult
    }

    static func hasAccessorBody(_ block: AccessorBlockSyntax?) -> Bool {
        guard let block else { return false }
        switch block.accessors {
        case .getter:
            return true
        case .accessors(let list):
            return list.contains { $0.body != nil }
        }
    }

    static func finalize(
        descriptor: CallableDescriptor,
        statements: CodeBlockItemListSyntax?,
        outerShadows: Set<String> = [],
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        guard let statements else {
            return makeEmpty(descriptor: descriptor)
        }
        let loweringCtx = LoweringContext(
            functionName: descriptor.recursionName,
            converter: context.converter
        )
        let controlResult = ControlFlowLowerer.lower(statements: statements, context: loweringCtx)
        let usageResult = UsageScanner.scan(
            statements: statements,
            parameters: descriptor.signature.parameters,
            owner: UsageOwnerContext(
                ownerType: descriptor.ownerKey?.qualifiedName,
                isStaticContext: descriptor.signature.isStatic,
                sameTypeMemberNames: descriptor.sameTypeMemberNames,
                typeAliases: descriptor.effectiveTypeAliases
            ),
            controlFlow: controlResult,
            converter: context.converter,
            outerShadows: outerShadows
        )
        return makeResult(descriptor: descriptor, controlFlow: controlResult.node, usageResult: usageResult)
    }

    static func finalizeAccessors(
        descriptor: CallableDescriptor,
        accessorBlock: AccessorBlockSyntax?,
        context: ExtractionContext
    ) -> [(FunctionFacts, UsageScanResult)] {
        guard let accessorBlock, hasAccessorBody(accessorBlock) else {
            return [makeEmpty(descriptor: descriptor)]
        }
        switch accessorBlock.accessors {
        case .getter(let statements):
            return [finalize(descriptor: descriptor, statements: statements, context: context)]
        case .accessors(let list):
            let bodied = list.filter { $0.body != nil }
            return finalizeAccessorList(bodied, descriptor: descriptor, context: context)
        }
    }

    private static func finalizeAccessorList(
        _ accessors: AccessorDeclListSyntax,
        descriptor: CallableDescriptor,
        context: ExtractionContext
    ) -> [(FunctionFacts, UsageScanResult)] {
        var scans: [RawAccessorScan] = []
        var readParamNames: Set<String> = []
        for accessor in accessors {
            guard let body = accessor.body else { continue }
            let loweringCtx = LoweringContext(
                functionName: descriptor.recursionName,
                converter: context.converter
            )
            let controlResult = ControlFlowLowerer.lower(statements: body.statements, context: loweringCtx)
            let usageResult = UsageAccessorScanner.scanAccessor(
                accessor,
                parameters: descriptor.signature.parameters,
                owner: UsageOwnerContext(
                    ownerType: descriptor.ownerKey?.qualifiedName,
                    isStaticContext: descriptor.signature.isStatic,
                    sameTypeMemberNames: descriptor.sameTypeMemberNames,
                    typeAliases: descriptor.effectiveTypeAliases
                ),
                controlFlow: controlResult,
                converter: context.converter
            )
            recordReadParams(
                descriptor.signature.parameters,
                unread: usageResult.usage.unreadParameters,
                into: &readParamNames
            )
            scans.append(RawAccessorScan(accessor: accessor, controlFlow: controlResult, usageResult: usageResult))
        }
        let combinedUnread = descriptor.signature.parameters.filter {
            !$0.isWildcard && !readParamNames.contains($0.name)
        }
        return scans.enumerated().map { index, scan in
            buildAccessorResult(
                scan: scan,
                isPrimary: index == 0,
                descriptor: descriptor,
                combinedUnread: combinedUnread,
                context: context
            )
        }
    }

    private static func recordReadParams(
        _ parameters: [ParameterFacts],
        unread: [ParameterFacts],
        into readNames: inout Set<String>
    ) {
        let unreadNames = Set(unread.map(\.name))
        for param in parameters where !param.isWildcard && !unreadNames.contains(param.name) {
            readNames.insert(param.name)
        }
    }

    private static func buildAccessorResult(
        scan: RawAccessorScan,
        isPrimary: Bool,
        descriptor: CallableDescriptor,
        combinedUnread: [ParameterFacts],
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        let signature = isPrimary
            ? descriptor.signature
            : FunctionSignatureFacts(
                access: descriptor.signature.access,
                isStatic: descriptor.signature.isStatic,
                isOverride: descriptor.signature.isOverride,
                hasBody: true,
                returnCount: 0,
                parameters: []
            )
        let accessorDescriptor = CallableDescriptor(
            name: "\(descriptor.name).\(scan.accessor.accessorSpecifier.text)",
            ownerKey: descriptor.ownerKey,
            kind: descriptor.kind,
            span: SyntaxHelpers.span(for: scan.accessor, context: context),
            signature: signature,
            recursionName: nil
        )
        let baseUsage = scan.usageResult.usage
        let adjustedUsage = FunctionUsageFacts(
            unreadParameters: isPrimary ? combinedUnread : [],
            locals: baseUsage.locals,
            calls: baseUsage.calls,
            selfFieldAccesses: baseUsage.selfFieldAccesses,
            selfMethodCalls: baseUsage.selfMethodCalls,
            wrappedAccessorField: baseUsage.wrappedAccessorField,
            emptyCatchLines: baseUsage.emptyCatchLines,
            loopCountHits: baseUsage.loopCountHits,
            memberReferences: baseUsage.memberReferences
        )
        let adjustedScan = UsageScanResult(
            usage: adjustedUsage,
            readMemberNames: scan.usageResult.readMemberNames,
            calledMemberNames: scan.usageResult.calledMemberNames
        )
        return makeResult(
            descriptor: accessorDescriptor,
            controlFlow: scan.controlFlow.node,
            usageResult: adjustedScan
        )
    }

    private static func makeEmpty(descriptor: CallableDescriptor) -> (FunctionFacts, UsageScanResult) {
        let emptyResult = UsageScanResult(usage: .empty, readMemberNames: [], calledMemberNames: [])
        return makeResult(descriptor: descriptor, controlFlow: .empty, usageResult: emptyResult)
    }

    private static func makeResult(
        descriptor: CallableDescriptor,
        controlFlow: ControlNode,
        usageResult: UsageScanResult
    ) -> (FunctionFacts, UsageScanResult) {
        let facts = FunctionFacts(
            name: descriptor.name,
            ownerType: descriptor.ownerType,
            ownerKey: descriptor.ownerKey,
            kind: descriptor.kind,
            span: descriptor.span,
            signature: descriptor.signature,
            controlFlow: controlFlow,
            usage: usageResult.usage,
            byteOffsetRange: descriptor.byteOffsetRange
        )
        return (facts, usageResult)
    }
}
