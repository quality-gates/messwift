import SwiftSyntax

enum TypeAliasExtractor {
    private static let nonClosureBuiltinTypes: Set<String> = [
        "Int", "Int8", "Int16", "Int32", "Int64",
        "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
        "Float", "Float16", "Float32", "Float64", "Double",
        "Bool", "String", "Substring", "Character", "StaticString",
        "Void", "Never", "Array", "Dictionary", "Set",
        "Range", "ClosedRange", "Data", "URL", "Date", "UUID", "Decimal",
    ]

    private static let stdlibQualifierPrefixes: Set<String> = ["Swift", "Foundation"]

    static func isNonClosureParameterType(
        _ type: TypeSyntax,
        ownerType: String? = nil,
        typeAliases: [String: String] = [:]
    ) -> Bool {
        let base = unwrappedType(type)
        if base.is(FunctionTypeSyntax.self) {
            return false
        }
        if base.is(ArrayTypeSyntax.self) || base.is(DictionaryTypeSyntax.self) {
            return true
        }
        guard let name = namedType(from: base) else {
            return false
        }
        if TypeAliasPathResolver.resolvesToFunction(name, ownerType: ownerType, aliases: typeAliases) {
            return false
        }
        let resolved = TypeAliasPathResolver.resolve(name, ownerType: ownerType, aliases: typeAliases)
        return isKnownNonClosureBuiltinName(resolved)
    }

    private static func isKnownNonClosureBuiltinName(_ name: String) -> Bool {
        let parts = name.split(separator: ".").map(String.init)
        if parts.count == 1 {
            return nonClosureBuiltinTypes.contains(parts[0])
        }
        if parts.count == 2, stdlibQualifierPrefixes.contains(parts[0]) {
            return nonClosureBuiltinTypes.contains(parts[1])
        }
        return false
    }

    static func isCallableBinding(_ binding: PatternBindingSyntax) -> Bool {
        if let type = binding.typeAnnotation?.type, unwrappedType(type).is(FunctionTypeSyntax.self) {
            return true
        }
        if let initializer = binding.initializer?.value, initializer.is(ClosureExprSyntax.self) {
            return true
        }
        return false
    }

    static func namedType(from type: TypeSyntax) -> String? {
        let base = unwrappedType(type)
        if let ident = base.as(IdentifierTypeSyntax.self) {
            return SyntaxHelpers.normalizedIdentifier(ident.name.text)
        }
        if let member = base.as(MemberTypeSyntax.self) {
            let leaf = SyntaxHelpers.normalizedIdentifier(member.name.text)
            guard let prefix = namedType(from: member.baseType) else {
                return leaf
            }
            return "\(prefix).\(leaf)"
        }
        return nil
    }

    static func recordTypeAlias(
        _ alias: TypeAliasDeclSyntax,
        ownerKey: TypeKey?,
        defaultAccess: AccessLevel = .internal,
        accumulator: inout DeclarationAccumulator
    ) {
        guard let target = typeAliasTarget(from: alias.initializer.value) else { return }
        let aliasName = SyntaxHelpers.normalizedIdentifier(alias.name.text)
        let key = ownerKey.map { "\($0.qualifiedName).\(aliasName)" } ?? aliasName
        let access = SyntaxHelpers.accessLevel(from: alias.modifiers, defaultAccess: defaultAccess)
        if ownerKey?.privateFile != nil || access.isPrivateSurface {
            accumulator.privateTypeAliasTargets[key] = target
        } else {
            accumulator.typeAliasTargets[key] = target
        }
    }

    static func typeAliasTarget(from type: TypeSyntax) -> String? {
        let base = unwrappedType(type)
        if base.is(FunctionTypeSyntax.self) {
            return TypeAliasPathResolver.functionTypeSentinel
        }
        return namedType(from: base)
    }

    private static func unwrappedType(_ type: TypeSyntax) -> TypeSyntax {
        if let optional = type.as(OptionalTypeSyntax.self) {
            return unwrappedType(optional.wrappedType)
        }
        if let implicit = type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
            return unwrappedType(implicit.wrappedType)
        }
        if let attributed = type.as(AttributedTypeSyntax.self) {
            return unwrappedType(attributed.baseType)
        }
        if let tuple = type.as(TupleTypeSyntax.self),
           tuple.elements.count == 1,
           let only = tuple.elements.first {
            return unwrappedType(only.type)
        }
        if let genericOptional = optionalArgumentType(of: type) {
            return unwrappedType(genericOptional)
        }
        return type
    }

    private static func optionalArgumentType(of type: TypeSyntax) -> TypeSyntax? {
        if let ident = type.as(IdentifierTypeSyntax.self),
           SyntaxHelpers.normalizedIdentifier(ident.name.text) == "Optional" {
            return singleGenericArgument(in: ident.genericArgumentClause)
        }
        if let member = type.as(MemberTypeSyntax.self),
           SyntaxHelpers.normalizedIdentifier(member.name.text) == "Optional",
           namedType(from: member.baseType) == "Swift" {
            return singleGenericArgument(in: member.genericArgumentClause)
        }
        return nil
    }

    private static func singleGenericArgument(in clause: GenericArgumentClauseSyntax?) -> TypeSyntax? {
        guard let args = clause?.arguments, args.count == 1 else {
            return nil
        }
        return args.first?.argument
    }
}
