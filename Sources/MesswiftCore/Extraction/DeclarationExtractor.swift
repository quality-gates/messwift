import SwiftSyntax

struct DeclarationAccumulator {
    var typeFragments: [TypeFragment] = []
    var freeFunctions: [FunctionFacts] = []
    var globals: [GlobalVarFacts] = []
}

struct TypeHeader {
    let qualifiedName: String
    let kind: TypeKind
    let isExtension: Bool
    let access: AccessLevel
    let span: SourceSpan
    let inheritance: InheritanceClauseSyntax?
    let genericParams: GenericParameterClauseSyntax?
    let memberBlock: MemberBlockSyntax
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
                inheritance: cls.inheritanceClause,
                genericParams: cls.genericParameterClause,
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
                inheritance: str.inheritanceClause,
                genericParams: str.genericParameterClause,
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
                inheritance: enm.inheritanceClause,
                genericParams: enm.genericParameterClause,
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
                inheritance: act.inheritanceClause,
                genericParams: act.genericParameterClause,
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
                inheritance: proto.inheritanceClause,
                genericParams: nil,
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
            inheritance: ext.inheritanceClause,
            genericParams: nil,
            memberBlock: ext.memberBlock
        )
    }

    private static func makeHeader(
        name: String,
        parentPrefix: String?,
        kind: TypeKind,
        modifiers: DeclModifierListSyntax,
        inheritance: InheritanceClauseSyntax?,
        genericParams: GenericParameterClauseSyntax?,
        memberBlock: MemberBlockSyntax,
        node: Syntax,
        context: ExtractionContext
    ) -> TypeHeader {
        let qualified = parentPrefix.map { "\($0).\(name)" } ?? name
        return TypeHeader(
            qualifiedName: qualified,
            kind: kind,
            isExtension: false,
            access: SyntaxHelpers.accessLevel(from: modifiers),
            span: SyntaxHelpers.span(for: node, context: context),
            inheritance: inheritance,
            genericParams: genericParams,
            memberBlock: memberBlock
        )
    }

    private static func normalizedExtendedTypeName(_ typeSyntax: TypeSyntax) -> String {
        if let ident = typeSyntax.as(IdentifierTypeSyntax.self) {
            return ident.name.text
        }
        if let member = typeSyntax.as(MemberTypeSyntax.self) {
            let base = normalizedExtendedTypeName(member.baseType)
            return "\(base).\(member.name.text)"
        }
        return typeSyntax.trimmedDescription
    }
}

enum DeclarationExtractor {
    static func extract(tree: SourceFileSyntax, context: ExtractionContext) -> FileFacts {
        var accumulator = DeclarationAccumulator()
        extractStatements(tree.statements, context: context, accumulator: &accumulator)
        let refs = FileReferenceScanner.scan(tree: tree)
        return FileFacts(
            path: context.path,
            module: context.module,
            typeFragments: accumulator.typeFragments,
            freeFunctions: accumulator.freeFunctions,
            globals: accumulator.globals,
            mutatedIdentifiers: refs.mutatedIdentifiers,
            mutatedQualifiedMembers: refs.mutatedQualifiedMembers,
            referencedMemberNames: refs.referencedMemberNames,
            typeQualifiedCalls: refs.typeQualifiedCalls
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
            return
        }
        if let variable = decl.as(VariableDeclSyntax.self) {
            collectTopLevelGlobals(variable, context: context, accumulator: &accumulator)
            return
        }
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            for clause in ifConfig.clauses {
                if case .statements(let stmts) = clause.elements {
                    extractStatements(stmts, context: context, accumulator: &accumulator)
                }
            }
        }
    }

    private static func collectTopLevelGlobals(
        _ variable: VariableDeclSyntax,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        guard variable.bindingSpecifier.tokenKind == .keyword(.var) else { return }
        for binding in variable.bindings where isStoredBinding(binding) {
            for (name, line) in PatternNameExtractor.names(from: binding.pattern, converter: context.converter) {
                accumulator.globals.append(
                    GlobalVarFacts(name: name, ownerType: nil, line: line, isStatic: false)
                )
            }
        }
    }
}

struct TypeMemberAccumulator {
    var fields: [FieldFacts] = []
    var methods: [FunctionFacts] = []
    var readMemberNames: Set<String> = []
    var calledMemberNames: Set<String> = []
}

enum TypeFragmentBuilder {
    static func build(
        header: TypeHeader,
        context: ExtractionContext,
        accumulator: inout DeclarationAccumulator
    ) {
        let key = TypeKey(
            module: context.module,
            qualifiedName: header.qualifiedName,
            privateFile: header.access.isPrivateSurface ? context.path : nil
        )
        let inherited = CouplingScanner.collectInheritedNames(from: header.inheritance)
        let synthesized = !inherited.isDisjoint(with: CouplingScanner.synthesizedProtocols)
        let shortName = header.qualifiedName.split(separator: ".").last.map(String.init) ?? header.qualifiedName
        let coupled = CouplingScanner.scanTypeCoupling(
            members: header.memberBlock,
            inheritance: header.inheritance,
            genericParams: header.genericParams,
            excluding: [header.qualifiedName, shortName]
        )
        let defaultAccess = defaultMemberAccess(for: header)

        var members = TypeMemberAccumulator()
        for item in header.memberBlock.members {
            processMember(
                item.decl,
                ownerKey: key,
                defaultAccess: defaultAccess,
                context: context,
                members: &members,
                accumulator: &accumulator
            )
        }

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
                coupledTypes: coupled,
                inheritedTypes: inherited,
                conformsToSynthesizedProtocol: synthesized,
                readMemberNames: members.readMemberNames,
                calledMemberNames: members.calledMemberNames
            )
        )
        accumulator.typeFragments.append(fragment)
    }

    private static func defaultMemberAccess(for header: TypeHeader) -> AccessLevel {
        guard header.isExtension else { return .internal }
        switch header.access {
        case .open, .public, .package, .fileprivate, .private:
            return header.access
        case .internal:
            return .internal
        }
    }

    private static func processMember(
        _ decl: DeclSyntax,
        ownerKey: TypeKey,
        defaultAccess: AccessLevel,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator,
        accumulator: inout DeclarationAccumulator
    ) {
        if let nested = TypeHeaderFactory.make(
            from: decl,
            parentPrefix: ownerKey.qualifiedName,
            context: context
        ) {
            build(header: nested, context: context, accumulator: &accumulator)
            return
        }
        if let variable = decl.as(VariableDeclSyntax.self) {
            extractProperty(
                variable,
                ownerKey: ownerKey,
                defaultAccess: defaultAccess,
                context: context,
                members: &members,
                accumulator: &accumulator
            )
            return
        }
        extractCallableMember(
            decl,
            ownerKey: ownerKey,
            defaultAccess: defaultAccess,
            context: context,
            members: &members
        )
    }

    private static func extractProperty(
        _ variable: VariableDeclSyntax,
        ownerKey: TypeKey,
        defaultAccess: AccessLevel,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator,
        accumulator: inout DeclarationAccumulator
    ) {
        let isMutable = variable.bindingSpecifier.tokenKind == .keyword(.var)
        let isStatic = SyntaxHelpers.isStatic(variable.modifiers)
        let access = SyntaxHelpers.accessLevel(from: variable.modifiers, defaultAccess: defaultAccess)

        for binding in variable.bindings {
            let isStored = DeclarationExtractor.isStoredBinding(binding)
            for (name, line) in PatternNameExtractor.names(from: binding.pattern, converter: context.converter) {
                members.fields.append(
                    FieldFacts(
                        name: name,
                        line: line,
                        access: access,
                        isStatic: isStatic,
                        isMutable: isMutable,
                        isStored: isStored
                    )
                )
                if isStatic && isMutable && isStored {
                    accumulator.globals.append(
                        GlobalVarFacts(
                            name: name,
                            ownerType: ownerKey.qualifiedName,
                            line: line,
                            isStatic: true
                        )
                    )
                }
            }
            scanPropertyBody(
                initializer: binding.initializer?.value,
                accessorBlock: binding.accessorBlock,
                ownerType: ownerKey.qualifiedName,
                isStatic: isStatic,
                converter: context.converter,
                members: &members
            )
        }
    }

    private static func scanPropertyBody(
        initializer: ExprSyntax?,
        accessorBlock: AccessorBlockSyntax?,
        ownerType: String,
        isStatic: Bool,
        converter: SourceLocationConverter,
        members: inout TypeMemberAccumulator
    ) {
        guard initializer != nil || accessorBlock != nil else { return }
        var state = UsageScopeState(
            ownerType: ownerType,
            isStatic: isStatic,
            parameters: [],
            converter: converter
        )
        if let initializer {
            UsageExprScanner.scanRead(initializer, state: &state)
        }
        UsageScanner.scanAccessorBlock(accessorBlock, state: &state)
        members.readMemberNames.formUnion(state.readMemberNames)
        members.calledMemberNames.formUnion(state.calledMemberNames)
    }

    private static func extractCallableMember(
        _ decl: DeclSyntax,
        ownerKey: TypeKey,
        defaultAccess: AccessLevel,
        context: ExtractionContext,
        members: inout TypeMemberAccumulator
    ) {
        let extracted: (FunctionFacts, UsageScanResult)?
        if let fn = decl.as(FunctionDeclSyntax.self) {
            extracted = CallableExtractor.extractFunction(
                fn,
                ownerKey: ownerKey,
                defaultAccess: defaultAccess,
                context: context
            )
        } else if let initializer = decl.as(InitializerDeclSyntax.self) {
            extracted = CallableExtractor.extractInitializer(
                initializer,
                ownerKey: ownerKey,
                defaultAccess: defaultAccess,
                context: context
            )
        } else if let deinitializer = decl.as(DeinitializerDeclSyntax.self) {
            extracted = CallableExtractor.extractDeinitializer(
                deinitializer,
                ownerKey: ownerKey,
                context: context
            )
        } else if let sub = decl.as(SubscriptDeclSyntax.self) {
            extracted = CallableExtractor.extractSubscript(
                sub,
                ownerKey: ownerKey,
                defaultAccess: defaultAccess,
                context: context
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
}

struct CallableDescriptor {
    let name: String
    let ownerKey: TypeKey?
    let kind: CallableKind
    let span: SourceSpan
    let signature: FunctionSignatureFacts
    let recursionName: String?
}

enum CallableExtractor {
    static func extractFunction(
        _ decl: FunctionDeclSyntax,
        ownerKey: TypeKey?,
        defaultAccess: AccessLevel,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        let name = decl.name.text
        let params = SyntaxHelpers.parameters(
            from: decl.signature.parameterClause,
            converter: context.converter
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
            signature: signature,
            recursionName: name
        )
        return finalize(descriptor: descriptor, statements: decl.body?.statements, context: context)
    }

    static func extractInitializer(
        _ decl: InitializerDeclSyntax,
        ownerKey: TypeKey,
        defaultAccess: AccessLevel,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        let params = SyntaxHelpers.parameters(
            from: decl.signature.parameterClause,
            converter: context.converter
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
            recursionName: nil
        )
        return finalize(descriptor: descriptor, statements: decl.body?.statements, context: context)
    }

    static func extractDeinitializer(
        _ decl: DeinitializerDeclSyntax,
        ownerKey: TypeKey,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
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
            recursionName: nil
        )
        return finalize(descriptor: descriptor, statements: decl.body?.statements, context: context)
    }

    static func extractSubscript(
        _ decl: SubscriptDeclSyntax,
        ownerKey: TypeKey,
        defaultAccess: AccessLevel,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        let params = SyntaxHelpers.parameters(
            from: decl.parameterClause,
            converter: context.converter
        )
        let statements = subscriptStatements(from: decl.accessorBlock)
        let signature = FunctionSignatureFacts(
            access: SyntaxHelpers.accessLevel(from: decl.modifiers, defaultAccess: defaultAccess),
            isStatic: SyntaxHelpers.isStatic(decl.modifiers),
            isOverride: SyntaxHelpers.isOverride(decl.modifiers),
            hasBody: statements != nil,
            returnCount: SyntaxHelpers.returnCount(from: decl.returnClause),
            parameters: params
        )
        let descriptor = CallableDescriptor(
            name: "subscript",
            ownerKey: ownerKey,
            kind: .subscriptDecl,
            span: SyntaxHelpers.span(for: decl, context: context),
            signature: signature,
            recursionName: nil
        )
        return finalize(descriptor: descriptor, statements: statements, context: context)
    }

    private static func subscriptStatements(from block: AccessorBlockSyntax?) -> CodeBlockItemListSyntax? {
        guard let block else { return nil }
        switch block.accessors {
        case .getter(let stmts):
            return stmts
        case .accessors(let list):
            var items: [CodeBlockItemSyntax] = []
            for accessor in list {
                if let body = accessor.body {
                    items.append(contentsOf: body.statements)
                }
            }
            return items.isEmpty ? nil : CodeBlockItemListSyntax(items)
        }
    }

    private static func finalize(
        descriptor: CallableDescriptor,
        statements: CodeBlockItemListSyntax?,
        context: ExtractionContext
    ) -> (FunctionFacts, UsageScanResult) {
        guard let statements else {
            let emptyResult = UsageScanResult(usage: .empty, readMemberNames: [], calledMemberNames: [])
            let facts = FunctionFacts(
                name: descriptor.name,
                ownerType: descriptor.ownerKey?.qualifiedName,
                ownerKey: descriptor.ownerKey,
                kind: descriptor.kind,
                span: descriptor.span,
                signature: descriptor.signature,
                controlFlow: .empty,
                usage: .empty
            )
            return (facts, emptyResult)
        }

        let loweringCtx = LoweringContext(
            functionName: descriptor.recursionName,
            converter: context.converter
        )
        let controlResult = ControlFlowLowerer.lower(statements: statements, context: loweringCtx)
        let usageResult = UsageScanner.scan(
            statements: statements,
            parameters: descriptor.signature.parameters,
            ownerType: descriptor.ownerKey?.qualifiedName,
            isStatic: descriptor.signature.isStatic,
            controlFlow: controlResult,
            converter: context.converter
        )
        let facts = FunctionFacts(
            name: descriptor.name,
            ownerType: descriptor.ownerKey?.qualifiedName,
            ownerKey: descriptor.ownerKey,
            kind: descriptor.kind,
            span: descriptor.span,
            signature: descriptor.signature,
            controlFlow: controlResult.node,
            usage: usageResult.usage
        )
        return (facts, usageResult)
    }
}
