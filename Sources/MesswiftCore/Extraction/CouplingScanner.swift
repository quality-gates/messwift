import SwiftSyntax

public enum CouplingScanner {
    public static let builtinTypes: Set<String> = [
        "Int", "Int8", "Int16", "Int32", "Int64",
        "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
        "Float", "Float16", "Float32", "Float64", "Double",
        "Bool", "String", "Substring", "Character", "StaticString",
        "Void", "Never", "Any", "AnyObject", "Self",
        "Optional", "Array", "Dictionary", "Set", "Result", "Error",
        "Sendable", "Equatable", "Hashable", "Comparable",
        "Codable", "Encodable", "Decodable",
        "CustomStringConvertible", "CustomDebugStringConvertible",
        "CaseIterable", "Identifiable", "CodingKey",
        "Sequence", "Collection", "IteratorProtocol", "RawRepresentable",
    ]

    public static let synthesizedProtocols: Set<String> = [
        "Codable", "Decodable", "Encodable", "Equatable", "Hashable",
    ]

    static func collectInheritedNames(from clause: InheritanceClauseSyntax?) -> Set<String> {
        guard let clause else { return [] }
        var names: Set<String> = []
        for inherited in clause.inheritedTypes {
            if let qualified = CouplingTypeCollector.qualifiedTypeName(of: inherited.type) {
                names.insert(qualified)
            }
        }
        return names
    }

    static func conformsToSynthesizedProtocol(_ inherited: Set<String>) -> Bool {
        inherited.contains { name in
            if synthesizedProtocols.contains(name) {
                return true
            }
            if name.hasPrefix("Swift.") {
                return synthesizedProtocols.contains(String(name.dropFirst("Swift.".count)))
            }
            return false
        }
    }

    static func collectGenericParamNames(from clause: GenericParameterClauseSyntax?) -> Set<String> {
        guard let clause else { return [] }
        return Set(clause.parameters.map { SyntaxHelpers.normalizedIdentifier($0.name.text) })
    }

    static func scanTypeCoupling(
        members: MemberBlockSyntax,
        inheritance: InheritanceClauseSyntax?,
        genericParams: GenericParameterClauseSyntax?,
        genericWhere: GenericWhereClauseSyntax? = nil,
        enclosingGenericParams: Set<String> = [],
        excluding: Set<String>
    ) -> Set<String> {
        let genericNames = enclosingGenericParams.union(collectGenericParamNames(from: genericParams))
        let excluded = excluding.union(genericNames)
        var coupled: Set<String> = []
        if let inheritance {
            CouplingTypeCollector.collectTypes(
                from: Syntax(inheritance),
                excluding: excluded,
                genericParams: genericNames,
                into: &coupled
            )
        }
        CouplingTypeCollector.collectGenericConstraints(
            from: genericParams,
            excluding: excluded,
            genericParams: genericNames,
            into: &coupled
        )
        if let genericWhere {
            CouplingTypeCollector.collectTypes(
                from: Syntax(genericWhere),
                excluding: excluded,
                genericParams: genericNames,
                into: &coupled
            )
        }
        scanMemberList(members.members, excluding: excluded, genericParams: genericNames, into: &coupled)
        return coupled
    }

    static func extractTypes(from typeSyntax: TypeSyntax, excluding: Set<String>) -> Set<String> {
        var result: Set<String> = []
        CouplingTypeCollector.collectTypes(
            from: Syntax(typeSyntax),
            excluding: excluding,
            genericParams: [],
            into: &result
        )
        return result
    }

    private static func scanMemberList(
        _ members: MemberBlockItemListSyntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into coupled: inout Set<String>
    ) {
        for item in members {
            scanMember(item.decl, excluding: excluding, genericParams: genericParams, into: &coupled)
        }
    }

    private static func scanMember(
        _ decl: DeclSyntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into coupled: inout Set<String>
    ) {
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            scanIfConfig(ifConfig, excluding: excluding, genericParams: genericParams, into: &coupled)
            return
        }
        if let variable = decl.as(VariableDeclSyntax.self) {
            scanVariable(variable, excluding: excluding, genericParams: genericParams, into: &coupled)
            return
        }
        if let function = decl.as(FunctionDeclSyntax.self) {
            let localGenerics = genericParams.union(collectGenericParamNames(from: function.genericParameterClause))
            let localExcluded = excluding.union(localGenerics)
            CouplingTypeCollector.collectGenericConstraints(
                from: function.genericParameterClause,
                excluding: localExcluded,
                genericParams: localGenerics,
                into: &coupled
            )
            CouplingTypeCollector.collectTypes(
                from: Syntax(function.signature),
                excluding: localExcluded,
                genericParams: localGenerics,
                into: &coupled
            )
            if let whereClause = function.genericWhereClause {
                CouplingTypeCollector.collectTypes(
                    from: Syntax(whereClause),
                    excluding: localExcluded,
                    genericParams: localGenerics,
                    into: &coupled
                )
            }
            return
        }
        scanNonFuncMember(decl, excluding: excluding, genericParams: genericParams, into: &coupled)
    }

    private static func scanIfConfig(
        _ ifConfig: IfConfigDeclSyntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into coupled: inout Set<String>
    ) {
        for clause in ifConfig.clauses {
            if case .decls(let nested) = clause.elements {
                scanMemberList(nested, excluding: excluding, genericParams: genericParams, into: &coupled)
            }
        }
    }

    private static func scanVariable(
        _ variable: VariableDeclSyntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into coupled: inout Set<String>
    ) {
        for binding in variable.bindings {
            if let typeNode = binding.typeAnnotation?.type {
                CouplingTypeCollector.collectTypes(
                    from: Syntax(typeNode),
                    excluding: excluding,
                    genericParams: genericParams,
                    into: &coupled
                )
            }
            if let initExpr = binding.initializer?.value {
                CouplingExprScanner.collect(
                    from: Syntax(initExpr),
                    excluding: excluding,
                    genericParams: genericParams,
                    into: &coupled
                )
            }
        }
    }

    private static func scanNonFuncMember(
        _ decl: DeclSyntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into coupled: inout Set<String>
    ) {
        if let initializer = decl.as(InitializerDeclSyntax.self) {
            let localGenerics = genericParams.union(collectGenericParamNames(from: initializer.genericParameterClause))
            let localExcluded = excluding.union(localGenerics)
            CouplingTypeCollector.collectGenericConstraints(
                from: initializer.genericParameterClause,
                excluding: localExcluded,
                genericParams: localGenerics,
                into: &coupled
            )
            CouplingTypeCollector.collectTypes(
                from: Syntax(initializer.signature),
                excluding: localExcluded,
                genericParams: localGenerics,
                into: &coupled
            )
            if let whereClause = initializer.genericWhereClause {
                CouplingTypeCollector.collectTypes(
                    from: Syntax(whereClause),
                    excluding: localExcluded,
                    genericParams: localGenerics,
                    into: &coupled
                )
            }
            return
        }
        if let sub = decl.as(SubscriptDeclSyntax.self) {
            let localGenerics = genericParams.union(collectGenericParamNames(from: sub.genericParameterClause))
            let localExcluded = excluding.union(localGenerics)
            CouplingTypeCollector.collectGenericConstraints(
                from: sub.genericParameterClause,
                excluding: localExcluded,
                genericParams: localGenerics,
                into: &coupled
            )
            CouplingTypeCollector.collectTypes(
                from: Syntax(sub.parameterClause),
                excluding: localExcluded,
                genericParams: localGenerics,
                into: &coupled
            )
            CouplingTypeCollector.collectTypes(
                from: Syntax(sub.returnClause),
                excluding: localExcluded,
                genericParams: localGenerics,
                into: &coupled
            )
            if let whereClause = sub.genericWhereClause {
                CouplingTypeCollector.collectTypes(
                    from: Syntax(whereClause),
                    excluding: localExcluded,
                    genericParams: localGenerics,
                    into: &coupled
                )
            }
            return
        }
        if let enumCase = decl.as(EnumCaseDeclSyntax.self) {
            scanEnumCase(enumCase, excluding: excluding, genericParams: genericParams, into: &coupled)
        }
    }

    private static func scanEnumCase(
        _ enumCase: EnumCaseDeclSyntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into coupled: inout Set<String>
    ) {
        for element in enumCase.elements {
            guard let params = element.parameterClause?.parameters else { continue }
            for param in params {
                CouplingTypeCollector.collectTypes(
                    from: Syntax(param.type),
                    excluding: excluding,
                    genericParams: genericParams,
                    into: &coupled
                )
            }
        }
    }
}

private enum CouplingTypeCollector {
    static func collectTypes(
        from node: Syntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into result: inout Set<String>
    ) {
        if let conformance = node.as(ConformanceRequirementSyntax.self) {
            collectTypes(
                from: Syntax(conformance.rightType),
                excluding: excluding,
                genericParams: genericParams,
                into: &result
            )
            return
        }
        if let ident = node.as(IdentifierTypeSyntax.self) {
            recordTypeName(SyntaxHelpers.normalizedIdentifier(ident.name.text), excluding: excluding, into: &result)
            if let args = ident.genericArgumentClause {
                collectTypes(from: Syntax(args), excluding: excluding, genericParams: genericParams, into: &result)
            }
            return
        }
        if let member = node.as(MemberTypeSyntax.self) {
            let leaf = SyntaxHelpers.normalizedIdentifier(member.name.text)
            let qualified = qualifiedTypeName(of: TypeSyntax(member)) ?? leaf
            recordQualifiedTypeName(
                qualified,
                leaf: leaf,
                excluding: excluding,
                genericParams: genericParams,
                into: &result
            )
            if let args = member.genericArgumentClause {
                collectTypes(from: Syntax(args), excluding: excluding, genericParams: genericParams, into: &result)
            }
            collectGenericArgsOnly(
                from: Syntax(member.baseType),
                excluding: excluding,
                genericParams: genericParams,
                into: &result
            )
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            collectTypes(from: child, excluding: excluding, genericParams: genericParams, into: &result)
        }
    }

    static func collectGenericConstraints(
        from clause: GenericParameterClauseSyntax?,
        excluding: Set<String>,
        genericParams: Set<String>,
        into result: inout Set<String>
    ) {
        guard let clause else { return }
        for param in clause.parameters {
            if let inherited = param.inheritedType {
                collectTypes(from: Syntax(inherited), excluding: excluding, genericParams: genericParams, into: &result)
            }
        }
    }

    static func recordTypeName(
        _ name: String,
        excluding: Set<String>,
        into result: inout Set<String>
    ) {
        guard !CouplingScanner.builtinTypes.contains(name), !excluding.contains(name) else { return }
        result.insert(name)
    }

    static func recordQualifiedTypeName(
        _ qualified: String,
        leaf: String,
        excluding: Set<String>,
        genericParams: Set<String>,
        into result: inout Set<String>
    ) {
        let root = qualified.split(separator: ".").first.map(String.init) ?? qualified
        if root == "Self" || genericParams.contains(root) {
            return
        }
        if root == "Swift" && CouplingScanner.builtinTypes.contains(leaf) {
            return
        }
        recordTypeName(qualified, excluding: excluding, into: &result)
    }

    static func qualifiedTypeName(of type: TypeSyntax) -> String? {
        if let ident = type.as(IdentifierTypeSyntax.self) {
            return SyntaxHelpers.normalizedIdentifier(ident.name.text)
        }
        if let member = type.as(MemberTypeSyntax.self) {
            let leaf = SyntaxHelpers.normalizedIdentifier(member.name.text)
            if let base = qualifiedTypeName(of: member.baseType) {
                return "\(base).\(leaf)"
            }
            return leaf
        }
        return nil
    }

    private static func collectGenericArgsOnly(
        from node: Syntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into result: inout Set<String>
    ) {
        if let args = node.as(GenericArgumentClauseSyntax.self) {
            collectTypes(from: Syntax(args), excluding: excluding, genericParams: genericParams, into: &result)
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            collectGenericArgsOnly(from: child, excluding: excluding, genericParams: genericParams, into: &result)
        }
    }
}

private enum CouplingExprScanner {
    static func collect(
        from node: Syntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into result: inout Set<String>
    ) {
        if let typeNode = node.as(TypeSyntax.self) {
            CouplingTypeCollector.collectTypes(
                from: Syntax(typeNode),
                excluding: excluding,
                genericParams: genericParams,
                into: &result
            )
            return
        }
        if let member = node.as(MemberAccessExprSyntax.self) {
            collectMember(member, excluding: excluding, genericParams: genericParams, into: &result)
            return
        }
        if let ref = node.as(DeclReferenceExprSyntax.self) {
            let name = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
            if isNominalName(name) {
                CouplingTypeCollector.recordTypeName(name, excluding: excluding, into: &result)
            }
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            collect(from: child, excluding: excluding, genericParams: genericParams, into: &result)
        }
    }

    private static func collectMember(
        _ member: MemberAccessExprSyntax,
        excluding: Set<String>,
        genericParams: Set<String>,
        into result: inout Set<String>
    ) {
        // Only the uninterrupted type path from the root counts as a dependency.
        var names: [String] = []
        var current = member
        while let base = current.base {
            let name = SyntaxHelpers.normalizedIdentifier(current.declName.baseName.text)
            if isNominalName(name) {
                names.append(name)
            } else {
                names.removeAll(keepingCapacity: true)
            }
            if let parent = base.as(MemberAccessExprSyntax.self) {
                current = parent
                continue
            }
            guard let leaf = names.first, let ref = base.as(DeclReferenceExprSyntax.self) else {
                collect(from: Syntax(base), excluding: excluding, genericParams: genericParams, into: &result)
                return
            }
            let root = SyntaxHelpers.normalizedIdentifier(ref.baseName.text)
            guard isNominalName(root) else { return }
            names.append(root)
            CouplingTypeCollector.recordQualifiedTypeName(
                names.reversed().joined(separator: "."),
                leaf: leaf,
                excluding: excluding,
                genericParams: genericParams,
                into: &result
            )
            return
        }
    }

    private static func isNominalName(_ name: String) -> Bool {
        guard let first = name.first else { return false }
        return first.isUppercase
    }
}
