import SwiftSyntax

struct ExtractionContext {
    let path: String
    let module: String
    let converter: SourceLocationConverter
    let effectiveLOC: EffectiveLOC
    let typeAliases: [String: String]
    let sameTypePropertiesByType: [String: Set<String>]

    init(
        path: String,
        module: String,
        converter: SourceLocationConverter,
        effectiveLOC: EffectiveLOC,
        typeAliases: [String: String] = [:],
        sameTypePropertiesByType: [String: Set<String>] = [:]
    ) {
        self.path = path
        self.module = module
        self.converter = converter
        self.effectiveLOC = effectiveLOC
        self.typeAliases = typeAliases
        self.sameTypePropertiesByType = sameTypePropertiesByType
    }
}

enum SyntaxHelpers {
    static func accessLevel(
        from modifiers: DeclModifierListSyntax,
        defaultAccess: AccessLevel = .internal
    ) -> AccessLevel {
        for modifier in modifiers where modifier.detail == nil {
            if let level = accessFromToken(modifier.name.tokenKind) {
                return level
            }
        }
        return defaultAccess
    }

    static func isStatic(_ modifiers: DeclModifierListSyntax) -> Bool {
        modifiers.contains { modifier in
            modifier.name.tokenKind == .keyword(.static)
                || modifier.name.tokenKind == .keyword(.class)
        }
    }

    static func isLazy(_ binding: PatternBindingSyntax) -> Bool {
        let variable = binding.parent?.parent?.as(VariableDeclSyntax.self)
        return variable?.modifiers.contains { $0.name.tokenKind == .keyword(.lazy) } ?? false
    }

    static func isOverride(_ modifiers: DeclModifierListSyntax) -> Bool {
        modifiers.contains { $0.name.tokenKind == .keyword(.override) }
    }

    static func span(for node: some SyntaxProtocol, context: ExtractionContext) -> SourceSpan {
        let lowerBound = node.positionAfterSkippingLeadingTrivia
        let upperBound = node.endPositionBeforeTrailingTrivia
        let beginLine = max(1, context.converter.location(for: lowerBound).line)
        let endLoc = context.converter.location(for: upperBound)
        let rawEnd = (endLoc.column == 1 && endLoc.line > beginLine)
            ? endLoc.line - 1
            : endLoc.line
        let endLine = max(beginLine, rawEnd)
        let effective = context.effectiveLOC.count(from: beginLine, to: endLine)
        return SourceSpan(
            file: context.path,
            beginLine: beginLine,
            endLine: endLine,
            effectiveLines: effective
        )
    }

    static func line(of node: some SyntaxProtocol, converter: SourceLocationConverter) -> Int {
        max(1, converter.location(for: node.positionAfterSkippingLeadingTrivia).line)
    }

    static func returnCount(from returnClause: ReturnClauseSyntax?) -> Int {
        guard let type = returnClause?.type else { return 0 }
        if let ident = type.as(IdentifierTypeSyntax.self), ident.name.text == "Void" {
            return 0
        }
        if type.as(TupleTypeSyntax.self)?.elements.isEmpty == true { return 0 }
        if let tuple = TypeAliasExtractor.unwrappedType(type).as(TupleTypeSyntax.self),
           tuple.elements.count > 1 {
            return tuple.elements.count
        }
        return 1
    }

    /// The same text as `trimmedDescription`, without the copies of the syntax tree that it makes.
    static func trimmedText(of node: some SyntaxProtocol) -> String {
        let bytes = node.syntaxTextBytes
        let start = node.leadingTriviaLength.utf8Length
        let end = max(start, bytes.count - node.trailingTriviaLength.utf8Length)
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    static func normalizedIdentifier(_ raw: String) -> String {
        guard raw.count >= 2, raw.hasPrefix("`"), raw.hasSuffix("`") else {
            return raw
        }
        return String(raw.dropFirst().dropLast())
    }

    static func parameters(
        from clause: FunctionParameterClauseSyntax,
        converter: SourceLocationConverter,
        ownerType: String? = nil,
        typeAliases: [String: String] = [:]
    ) -> [ParameterFacts] {
        clause.parameters.map { param in
            let token = param.secondName ?? param.firstName
            let raw = token.text
            let name = normalizedIdentifier(raw)
            let firstRaw = param.firstName.text
            let externalLabel = firstRaw == "_" ? nil : normalizedIdentifier(firstRaw)
            return ParameterFacts(
                name: name,
                line: line(of: token, converter: converter),
                isWildcard: raw == "_",
                isInOut: isInOut(param.type),
                typeName: TypeAliasExtractor.namedType(from: param.type),
                hasDefaultValue: param.defaultValue != nil,
                isVariadic: param.ellipsis != nil,
                externalLabel: externalLabel,
                acceptsClosure: !TypeAliasExtractor.isNonClosureParameterType(
                    param.type,
                    ownerType: ownerType,
                    typeAliases: typeAliases
                )
            )
        }
    }

    static func isInOut(_ type: TypeSyntax) -> Bool {
        guard let attributed = type.as(AttributedTypeSyntax.self) else { return false }
        return attributed.specifiers.contains { element in
            if case .simpleTypeSpecifier(let simple) = element {
                return simple.specifier.tokenKind == .keyword(.inout)
            }
            return false
        }
    }

    private static func accessFromToken(_ kind: TokenKind) -> AccessLevel? {
        switch kind {
        case .keyword(.open): .open
        case .keyword(.public): .public
        case .keyword(.package): .package
        case .keyword(.internal): .internal
        case .keyword(.fileprivate): .fileprivate
        case .keyword(.private): .private
        default: nil
        }
    }
}

enum PropertyWrapperAttributeScanner {
    private static let nonWrapperAttributes: Set<String> = [
        "available", "backDeployed", "discardableResult", "dynamicCallable",
        "dynamicMemberLookup", "exclusivity", "frozen", "GKInspectable",
        "globalActor",
        "IBAction", "IBDesignable", "IBInspectable", "IBOutlet", "IBSegueAction",
        "inlinable", "MainActor", "noDerivative", "nonisolated", "nonobjc",
        "NSApplicationMain", "NSCopying", "NSManaged", "objc", "objcMembers",
        "preconcurrency", "propertyWrapper", "resultBuilder", "Sendable",
        "testable", "UIApplicationMain", "unchecked", "unknown", "usableFromInline",
        "warn_unqualified_access",
        "_alwaysEmitIntoClient", "_backDeploy", "_cdecl", "_disfavoredOverload",
        "_dynamicReplacement", "_effects", "_exported", "_expose", "_extern",
        "_hasInitialValue", "_hasStorage", "_implements", "_inline", "_lifetime",
        "_marker", "_noMetadata", "_nonSendable", "_objcRuntimeName", "_optimize",
        "_originallyDefinedIn", "_preInverseGenerics", "_projectedValueProperty",
        "_resultDependsOnSelf", "_section", "_semantics", "_silgen_name",
        "_specialize", "_spi", "_transparent", "_typeEraser", "_unavailableFromAsync",
        "_unchecked", "_used",
    ]

    static func hasPropertyWrapperAttribute(_ attributes: AttributeListSyntax) -> Bool {
        for element in attributes {
            switch element {
            case .attribute(let attr):
                let leaf = attributeLeafName(attr.attributeName)
                if !leaf.isEmpty, !nonWrapperAttributes.contains(leaf) {
                    return true
                }
            case .ifConfigDecl(let ifConfig):
                if ifConfigHasPropertyWrapperAttribute(ifConfig) {
                    return true
                }
            }
        }
        return false
    }

    private static func ifConfigHasPropertyWrapperAttribute(_ ifConfig: IfConfigDeclSyntax) -> Bool {
        for clause in ifConfig.clauses {
            if case .attributes(let nested) = clause.elements,
               hasPropertyWrapperAttribute(nested) {
                return true
            }
        }
        return false
    }

    private static func attributeLeafName(_ type: TypeSyntax) -> String {
        if let ident = type.as(IdentifierTypeSyntax.self) {
            return SyntaxHelpers.normalizedIdentifier(ident.name.text)
        }
        if let member = type.as(MemberTypeSyntax.self) {
            return SyntaxHelpers.normalizedIdentifier(member.name.text)
        }
        return ""
    }
}

enum CallArgumentExtractor {
    static func signature(
        of call: FunctionCallExprSyntax,
        dispatch: CallDispatchKind = .any
    ) -> CallSignature {
        var labels: [CallArgumentLabel] = []
        for arg in call.arguments {
            let isClosure = ExprUnwrapper.unwrapParentheses(arg.expression).is(ClosureExprSyntax.self)
            if let label = arg.label?.text {
                labels.append(.named(SyntaxHelpers.normalizedIdentifier(label), requiresClosure: isClosure))
            } else {
                labels.append(.unlabeled(requiresClosure: isClosure))
            }
        }
        if call.trailingClosure != nil {
            labels.append(.trailingClosure)
        }
        for extra in call.additionalTrailingClosures {
            let raw = extra.label.text
            if raw == "_" {
                labels.append(.unlabeled(requiresClosure: true))
            } else {
                labels.append(.named(SyntaxHelpers.normalizedIdentifier(raw), requiresClosure: true))
            }
        }
        return CallSignature(labels: labels, dispatch: dispatch)
    }

    static func explicitDeclLabels(from argumentNames: DeclNameArgumentsSyntax?) -> [CallArgumentLabel]? {
        guard let argumentNames else { return nil }
        return argumentNames.arguments.map { arg in
            let raw = arg.name.text
            return raw == "_" ? .unlabeled() : .named(SyntaxHelpers.normalizedIdentifier(raw))
        }
    }

    static func singleUnlabeledArgument(of call: FunctionCallExprSyntax) -> ExprSyntax? {
        guard call.arguments.count == 1,
              let only = call.arguments.first,
              only.label == nil,
              call.trailingClosure == nil,
              call.additionalTrailingClosures.isEmpty else {
            return nil
        }
        return only.expression
    }
}

struct PatternBindingName {
    let name: String
    let line: Int
    let isSelfKeyword: Bool
    let isEscaped: Bool
}

enum PatternNameExtractor {
    static func names(
        from pattern: PatternSyntax,
        converter: SourceLocationConverter
    ) -> [(String, Int)] {
        bindings(from: pattern, converter: converter).map { ($0.name, $0.line) }
    }

    static func bindings(
        from pattern: PatternSyntax,
        converter: SourceLocationConverter
    ) -> [PatternBindingName] {
        var result: [PatternBindingName] = []
        collect(pattern, converter: converter, into: &result)
        return result
    }

    private static func collect(
        _ pattern: PatternSyntax,
        converter: SourceLocationConverter,
        into result: inout [PatternBindingName]
    ) {
        if let ident = pattern.as(IdentifierPatternSyntax.self) {
            let raw = ident.identifier.text
            if raw != "_" {
                let name = SyntaxHelpers.normalizedIdentifier(raw)
                result.append(
                    PatternBindingName(
                        name: name,
                        line: SyntaxHelpers.line(of: ident.identifier, converter: converter),
                        isSelfKeyword: raw == "self",
                        isEscaped: raw.hasPrefix("`")
                    )
                )
            }
            return
        }
        if let tuple = pattern.as(TuplePatternSyntax.self) {
            for element in tuple.elements {
                collect(element.pattern, converter: converter, into: &result)
            }
            return
        }
        if let valueBinding = pattern.as(ValueBindingPatternSyntax.self) {
            collect(valueBinding.pattern, converter: converter, into: &result)
            return
        }
        if let exprPattern = pattern.as(ExpressionPatternSyntax.self) {
            collectFromExpr(Syntax(exprPattern.expression), converter: converter, into: &result)
        }
    }

    private static func collectFromExpr(
        _ node: Syntax,
        converter: SourceLocationConverter,
        into result: inout [PatternBindingName]
    ) {
        if let patternExpr = node.as(PatternExprSyntax.self) {
            collect(patternExpr.pattern, converter: converter, into: &result)
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            collectFromExpr(child, converter: converter, into: &result)
        }
    }
}
