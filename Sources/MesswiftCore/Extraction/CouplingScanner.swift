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
            if let name = baseTypeName(of: inherited.type) {
                names.insert(name)
            }
        }
        return names
    }

    static func collectGenericParamNames(from clause: GenericParameterClauseSyntax?) -> Set<String> {
        guard let clause else { return [] }
        return Set(clause.parameters.map(\.name.text))
    }

    static func scanTypeCoupling(
        members: MemberBlockSyntax,
        inheritance: InheritanceClauseSyntax?,
        genericParams: GenericParameterClauseSyntax?,
        excluding: Set<String>
    ) -> Set<String> {
        let excluded = excluding.union(collectGenericParamNames(from: genericParams))
        var coupled: Set<String> = []
        if let inheritance {
            collectTypes(from: Syntax(inheritance), excluding: excluded, into: &coupled)
        }
        for item in members.members {
            scanMember(item, excluding: excluded, into: &coupled)
        }
        return coupled
    }

    static func extractTypes(from typeSyntax: TypeSyntax, excluding: Set<String>) -> Set<String> {
        var result: Set<String> = []
        collectTypes(from: Syntax(typeSyntax), excluding: excluding, into: &result)
        return result
    }

    private static func scanMember(
        _ item: MemberBlockItemSyntax,
        excluding: Set<String>,
        into coupled: inout Set<String>
    ) {
        let decl = item.decl
        if let variable = decl.as(VariableDeclSyntax.self) {
            for binding in variable.bindings {
                if let typeNode = binding.typeAnnotation?.type {
                    collectTypes(from: Syntax(typeNode), excluding: excluding, into: &coupled)
                }
            }
            return
        }
        if let function = decl.as(FunctionDeclSyntax.self) {
            let localExcluded = excluding.union(collectGenericParamNames(from: function.genericParameterClause))
            collectTypes(from: Syntax(function.signature), excluding: localExcluded, into: &coupled)
            if let whereClause = function.genericWhereClause {
                collectTypes(from: Syntax(whereClause), excluding: localExcluded, into: &coupled)
            }
            return
        }
        scanNonFuncMember(decl, excluding: excluding, into: &coupled)
    }

    private static func scanNonFuncMember(
        _ decl: DeclSyntax,
        excluding: Set<String>,
        into coupled: inout Set<String>
    ) {
        if let initializer = decl.as(InitializerDeclSyntax.self) {
            let localExcluded = excluding.union(collectGenericParamNames(from: initializer.genericParameterClause))
            collectTypes(from: Syntax(initializer.signature), excluding: localExcluded, into: &coupled)
            return
        }
        if let sub = decl.as(SubscriptDeclSyntax.self) {
            let localExcluded = excluding.union(collectGenericParamNames(from: sub.genericParameterClause))
            collectTypes(from: Syntax(sub.parameterClause), excluding: localExcluded, into: &coupled)
            collectTypes(from: Syntax(sub.returnClause), excluding: localExcluded, into: &coupled)
        }
    }

    private static func collectTypes(
        from node: Syntax,
        excluding: Set<String>,
        into result: inout Set<String>
    ) {
        if let ident = node.as(IdentifierTypeSyntax.self) {
            recordTypeName(ident.name.text, excluding: excluding, into: &result)
            if let args = ident.genericArgumentClause {
                collectTypes(from: Syntax(args), excluding: excluding, into: &result)
            }
            return
        }
        if let member = node.as(MemberTypeSyntax.self) {
            recordTypeName(member.name.text, excluding: excluding, into: &result)
            if let args = member.genericArgumentClause {
                collectTypes(from: Syntax(args), excluding: excluding, into: &result)
            }
            collectGenericArgsOnly(from: Syntax(member.baseType), excluding: excluding, into: &result)
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            collectTypes(from: child, excluding: excluding, into: &result)
        }
    }

    private static func collectGenericArgsOnly(
        from node: Syntax,
        excluding: Set<String>,
        into result: inout Set<String>
    ) {
        if let args = node.as(GenericArgumentClauseSyntax.self) {
            collectTypes(from: Syntax(args), excluding: excluding, into: &result)
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            collectGenericArgsOnly(from: child, excluding: excluding, into: &result)
        }
    }

    private static func recordTypeName(
        _ name: String,
        excluding: Set<String>,
        into result: inout Set<String>
    ) {
        guard !builtinTypes.contains(name), !excluding.contains(name) else { return }
        result.insert(name)
    }

    private static func baseTypeName(of type: TypeSyntax) -> String? {
        if let ident = type.as(IdentifierTypeSyntax.self) {
            return ident.name.text
        }
        if let member = type.as(MemberTypeSyntax.self) {
            return member.name.text
        }
        return nil
    }
}
