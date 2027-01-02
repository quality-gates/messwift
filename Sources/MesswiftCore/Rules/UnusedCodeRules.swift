import Foundation

public enum UnusedCodeRules {
    public static let ruleSetName = "Unused Code Rules"

    public static let allEntries: [RuleEntry] = [
        unusedPrivateField(),
        unusedLocalVariable(),
        unusedPrivateMethod(),
        unusedFormalParameter(),
    ]

    public static var defaultRules: [ConfiguredRule] {
        allEntries.map { $0.makeConfiguredRule() }
    }

    private static func unusedPrivateField() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "UnusedPrivateField",
            phpmdClass: #"PHPMD\Rule\UnusedPrivateField"#,
            defaultRuleSet: ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "Avoid unused private fields such as '{0}'.",
                externalInfoURL: "https://phpmd.org/rules/unusedcode.html#unusedprivatefield",
                description: "Detects when a private field is declared and/or assigned a value, but not used.",
                since: "0.2"
            )
        )
        return RuleEntry(descriptor: descriptor, evaluator: .project(UnusedFieldEvaluator.evaluate))
    }

    private static func unusedLocalVariable() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "UnusedLocalVariable",
            phpmdClass: #"PHPMD\Rule\UnusedLocalVariable"#,
            defaultRuleSet: ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "Avoid unused local variables such as '{0}'.",
                externalInfoURL: "https://phpmd.org/rules/unusedcode.html#unusedlocalvariable",
                description: "Detects when a local variable is declared and/or assigned, but not used.",
                since: "0.2"
            ),
            defaultProperties: RuleProperties([
                "exceptions": "",
                "allow-unused-foreach-variables": "false",
            ]),
            knownProperties: ["exceptions", "allow-unused-foreach-variables"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function(UnusedBindingEvaluator.evaluateLocalVariables))
    }

    private static func unusedPrivateMethod() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "UnusedPrivateMethod",
            phpmdClass: #"PHPMD\Rule\UnusedPrivateMethod"#,
            defaultRuleSet: ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "Avoid unused private methods such as '{0}'.",
                externalInfoURL: "https://phpmd.org/rules/unusedcode.html#unusedprivatemethod",
                description: "Detects when a private method is declared but never called or referenced.",
                since: "0.2"
            )
        )
        return RuleEntry(descriptor: descriptor, evaluator: .project(UnusedMethodEvaluator.evaluate))
    }

    private static func unusedFormalParameter() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "UnusedFormalParameter",
            phpmdClass: #"PHPMD\Rule\UnusedFormalParameter"#,
            defaultRuleSet: ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "Avoid unused parameters such as '{0}'.",
                externalInfoURL: "https://phpmd.org/rules/unusedcode.html#unusedformalparameter",
                description: "Avoid passing parameters to functions or methods that are never used inside the body.",
                since: "0.2"
            )
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function(UnusedBindingEvaluator.evaluateFormalParameters))
    }
}

enum UnusedFieldEvaluator {
    static func evaluate(project: ProjectFacts, context: RuleContext) -> [Violation] {
        let sites = PrivateFieldSiteLookup(project: project)
        var violations: [Violation] = []
        for type in project.types where type.kind != .protocolDecl && !type.conformsToSynthesizedProtocol {
            let methodNames = Set(type.methods.map(\.name))
            for field in type.fields where isCheckablePrivateField(field) {
                let fieldFile = field.file.isEmpty ? type.primarySpan.file : field.file
                if !isPrivateFieldUsed(
                    field,
                    inFile: fieldFile,
                    methodNames: methodNames,
                    on: type,
                    in: project,
                    sites: sites
                ) {
                    let span = SourceSpan(file: fieldFile, beginLine: field.line, endLine: field.line, effectiveLines: 1)
                    violations.append(context.makeTypeViolation(for: type, span: span, args: [field.name]))
                }
            }
        }
        return violations
    }

    private static func isCheckablePrivateField(_ field: FieldFacts) -> Bool {
        field.isStored && field.access.isPrivateSurface
    }

    private static func isPrivateFieldUsed(
        _ field: FieldFacts,
        inFile fieldFile: String,
        methodNames: Set<String>,
        on type: TypeFacts,
        in project: ProjectFacts,
        sites: PrivateFieldSiteLookup
    ) -> Bool {
        let names = candidateFieldNames(for: field)
        if names.contains(where: { type.readMemberNames.contains($0) }) {
            return true
        }
        if field.isCallable || !methodNames.contains(field.name),
           names.contains(where: { type.calledMemberNames.contains($0) }) {
            return true
        }
        guard field.access == .fileprivate else {
            return names.contains { sites.hasRead(of: $0, field: field, on: type, inFile: fieldFile) }
        }
        let fileRefs = field.isCallable
            ? project.referencedMembersByFile[fieldFile]
            : project.referencedPropertiesByFile[fieldFile]
        return names.contains { fileRefs?.contains($0) == true }
    }

    private static func candidateFieldNames(for field: FieldFacts) -> [String] {
        guard field.hasPropertyWrapper else { return [field.name] }
        return [field.name, "$\(field.name)", "_\(field.name)"]
    }
}

private struct ShadowedLocalRange {
    let range: Range<Int>
    let typeName: String
}

private struct SiteMatchContext {
    let method: FunctionFacts
    let ownerType: TypeFacts
    var allowedRanges: [Range<Int>]?
    let excludedRanges: [Range<Int>]
    let shadowedRanges: [ShadowedLocalRange]
    var checkArity: Bool

    func contains(_ offset: Int) -> Bool {
        if let allowedRanges, !allowedRanges.contains(where: { $0.contains(offset) }) { return false }
        if excludedRanges.contains(where: { $0.contains(offset) }) { return false }
        return method.byteOffsetRange?.contains(offset) != true
    }

    static func shadowedLocalRanges(
        for type: TypeFacts,
        inFile file: String,
        in allTypes: [TypeFacts]
    ) -> [ShadowedLocalRange] {
        let components = Set(type.name.split(separator: ".").map(String.init))
        let outerRange = type.primarySpan.file == file ? type.localTypeScope?.enclosingBlockRange : nil
        return allTypes.compactMap { other in
            guard other.key != type.key,
                  components.contains(other.name),
                  other.primarySpan.file == file,
                  let otherScope = other.localTypeScope,
                  isAllowedShadowRange(otherScope, inside: outerRange) else {
                return nil
            }
            return ShadowedLocalRange(range: otherScope.shadowRange, typeName: other.name)
        }
    }

    private static func isAllowedShadowRange(_ inner: LocalTypeScope, inside outer: Range<Int>?) -> Bool {
        guard let outer else { return true }
        return inner.enclosingBlockRange != outer
            && inner.shadowRange.lowerBound >= outer.lowerBound
            && inner.shadowRange.upperBound <= outer.upperBound
    }

    static func hasMatchingStaticCurriedOverload(
        for method: FunctionFacts,
        curried: CallSignature,
        on type: TypeFacts
    ) -> Bool {
        let innerStatic: CallSignature
        if curried.exactMatch {
            guard curried.labels.count == 1 else { return false }
            innerStatic = CallSignature(labels: curried.labels, dispatch: .staticOnly, exactMatch: true)
        } else {
            innerStatic = CallSignature(labels: [.unlabeled()], dispatch: .staticOnly)
        }
        return type.methods.contains {
            $0.name == method.name
                && $0.signature.isStatic
                && CallSignatureMatcher.matches(innerStatic, for: $0)
        }
    }

    static func allowsCurried(
        literalKind: CurriedLiteralKind?,
        curried: CallSignature,
        for method: FunctionFacts,
        on type: TypeFacts
    ) -> Bool {
        guard let literalKind,
              hasMatchingStaticCurriedOverload(for: method, curried: curried, on: type) else {
            return true
        }
        return literalKind.matchesConformance(in: type.inheritedTypes)
    }
}

private struct NonLocalPrivateKey: Hashable {
    let module: String
    let name: String
    let file: String
}

private struct NonLocalSharedKey: Hashable {
    let module: String
    let name: String
}

private struct TypeAliasTable {
    let aliasesByFile: [String: [String: String]]
    let aliasesByModule: [String: [String: String]]

    init(files: [FileFacts]) {
        var aliasesByFile: [String: [String: String]] = [:]
        var aliasesByModule: [String: [String: String]] = [:]
        for file in files {
            var fileAliases = file.typeAliasTargets
            for (alias, target) in file.typeAliasTargets {
                aliasesByModule[file.module, default: [:]][alias] = target
            }
            for (alias, target) in file.privateTypeAliasTargets {
                fileAliases[alias] = target
            }
            aliasesByFile[file.path] = fileAliases
        }
        self.aliasesByFile = aliasesByFile
        self.aliasesByModule = aliasesByModule
    }

    func combined(file: String, module: String) -> [String: String] {
        var combined = aliasesByModule[module] ?? [:]
        if let fileAliases = aliasesByFile[file] {
            for (alias, target) in fileAliases {
                combined[alias] = target
            }
        }
        return combined
    }

    func resolve(
        _ typeName: String,
        ownerType: String?,
        file: String,
        module: String
    ) -> String {
        TypeAliasPathResolver.resolve(typeName, ownerType: ownerType, aliases: combined(file: file, module: module))
    }
}

private struct TypeOwnershipResolver {
    let aliases: TypeAliasTable
    let typesByShortName: [String: [TypeFacts]]
    let privateNonLocalTypes: [NonLocalPrivateKey: TypeFacts]
    let sharedNonLocalTypes: [NonLocalSharedKey: TypeFacts]

    init(project: ProjectFacts) {
        var privateTypes: [NonLocalPrivateKey: TypeFacts] = [:]
        var sharedTypes: [NonLocalSharedKey: TypeFacts] = [:]
        for type in project.types where type.localTypeScope == nil {
            if let privateFile = type.key.privateFile {
                privateTypes[NonLocalPrivateKey(module: type.key.module, name: type.name, file: privateFile)] = type
            } else {
                sharedTypes[NonLocalSharedKey(module: type.key.module, name: type.name)] = type
            }
        }
        self.aliases = TypeAliasTable(files: project.files)
        self.typesByShortName = Dictionary(grouping: project.types) { TypeRelation.shortName(of: $0.name) }
        self.privateNonLocalTypes = privateTypes
        self.sharedNonLocalTypes = sharedTypes
    }

    func isSubtype(_ startType: TypeFacts, of owner: TypeFacts) -> Bool {
        hasAncestor(of: startType, module: owner.key.module) { type, name in
            if let type { return type.key == owner.key }
            return matchesOwnerType(name, owner: owner)
        }
    }

    func shadows(_ name: String, in type: TypeFacts, file: String) -> Bool {
        func declaresMember(_ candidate: TypeFacts) -> Bool {
            func visible(_ access: AccessLevel, _ declarationFile: String) -> Bool {
                guard access.isPrivateSurface else { return true }
                guard file == declarationFile else { return false }
                return access == .fileprivate || type.key == candidate.key || type.name.hasPrefix("\(candidate.name).")
            }
            return candidate.methods.contains { $0.name == name && visible($0.signature.access, $0.span.file) }
                || candidate.fields.contains { $0.name == name && visible($0.access, $0.file) }
        }
        return declaresMember(type) || hasAncestor(of: type, module: type.key.module) { ancestor, _ in
            ancestor.map(declaresMember) ?? false
        }
    }

    private func hasAncestor(
        of startType: TypeFacts,
        module: String,
        matching matches: (TypeFacts?, String) -> Bool
    ) -> Bool {
        var visited: Set<TypeKey> = [startType.key]
        var queue = [startType]
        while let current = queue.popLast() {
            for inherited in current.inheritedTypes {
                let (superType, fallbackName) = resolveInheritedSupertype(
                    inherited,
                    inType: current,
                    module: module
                )
                if matches(superType, fallbackName) { return true }
                if let superType, visited.insert(superType.key).inserted {
                    queue.append(superType)
                }
            }
        }
        return false
    }

    func resolveInheritedSupertype(
        _ inherited: String,
        inType current: TypeFacts,
        module: String
    ) -> (type: TypeFacts?, fallbackName: String) {
        InheritanceScopeResolver.resolve(
            inherited,
            startScope: enclosingPrefix(of: current.name),
            file: current.primarySpan.file,
            module: module,
            resolver: self
        )
    }

    func resolveVisibleType(
        named name: String,
        enclosingName: String?,
        inFile file: String,
        module: String
    ) -> TypeFacts? {
        var prefix = enclosingName ?? ""
        while !prefix.isEmpty {
            if let hit = pickBestMatch(named: "\(prefix).\(name)", inFile: file, module: module) {
                return hit
            }
            prefix = enclosingPrefix(of: prefix)
        }
        return pickBestMatch(named: name, inFile: file, module: module)
    }

    func pickBestMatch(named name: String, inFile file: String, module: String) -> TypeFacts? {
        if let privateMatch = privateNonLocalTypes[NonLocalPrivateKey(module: module, name: name, file: file)] {
            return privateMatch
        }
        return sharedNonLocalTypes[NonLocalSharedKey(module: module, name: name)]
    }

    func enclosingPrefix(of qualifiedName: String) -> String {
        guard let dot = qualifiedName.lastIndex(of: ".") else { return "" }
        return String(qualifiedName[..<dot])
    }

    func matchesOwnerType(_ explicitType: String, owner: TypeFacts) -> Bool {
        explicitType == "Self"
            || explicitType == owner.name
            || owner.name.hasSuffix(".\(explicitType)")
            || explicitType == "\(owner.key.module).\(owner.name)"
    }
}

private enum InheritanceScopeResolver {
    private enum ScopeStep {
        case nominal(TypeFacts)
        case alias(target: String, nextScope: String)
        case none
    }

    static func resolve(
        _ inherited: String,
        startScope: String,
        file: String,
        module: String,
        resolver: TypeOwnershipResolver
    ) -> (type: TypeFacts?, fallbackName: String) {
        let aliases = resolver.aliases.combined(file: file, module: module)
        var currentName = inherited
        var currentScope = startScope
        var visited: Set<String> = ["\(currentScope)|\(currentName)"]
        for _ in 0..<8 {
            switch lookupStep(
                name: currentName,
                startScope: currentScope,
                file: file,
                module: module,
                aliases: aliases,
                resolver: resolver
            ) {
            case .nominal(let type):
                return (type, type.name)
            case .alias(let target, let nextScope):
                let stateKey = "\(nextScope)|\(target)"
                guard visited.insert(stateKey).inserted else {
                    return (nil, target)
                }
                currentName = target
                currentScope = nextScope
            case .none:
                return (nil, currentName)
            }
        }
        return (nil, currentName)
    }

    private static func lookupStep(
        name: String,
        startScope: String,
        file: String,
        module: String,
        aliases: [String: String],
        resolver: TypeOwnershipResolver
    ) -> ScopeStep {
        var scope = startScope
        while true {
            let candidate = scope.isEmpty ? name : "\(scope).\(name)"
            if let direct = resolver.pickBestMatch(named: candidate, inFile: file, module: module) {
                return .nominal(direct)
            }
            if let match = aliasMatch(for: name, inScope: scope, aliases: aliases) {
                return .alias(target: match.target, nextScope: resolver.enclosingPrefix(of: match.key))
            }
            if scope.isEmpty { break }
            scope = resolver.enclosingPrefix(of: scope)
        }
        return .none
    }

    private static func aliasMatch(
        for name: String,
        inScope scope: String,
        aliases: [String: String]
    ) -> (key: String, target: String)? {
        let candidate = scope.isEmpty ? name : "\(scope).\(name)"
        if let direct = aliases[candidate], direct != TypeAliasPathResolver.functionTypeSentinel {
            return (candidate, direct)
        }
        let parts = name.split(separator: ".").map(String.init)
        guard parts.count > 1 else { return nil }
        for prefixLen in stride(from: parts.count - 1, through: 1, by: -1) {
            let prefix = parts[0..<prefixLen].joined(separator: ".")
            let key = scope.isEmpty ? prefix : "\(scope).\(prefix)"
            if let target = aliases[key], target != TypeAliasPathResolver.functionTypeSentinel {
                let tail = parts[prefixLen...].joined(separator: ".")
                return (key, "\(target).\(tail)")
            }
        }
        return nil
    }
}

private enum TypeRelation {
    static func shortName(of qualifiedName: String) -> String {
        guard let dot = qualifiedName.lastIndex(of: ".") else { return qualifiedName }
        return String(qualifiedName[qualifiedName.index(after: dot)...])
    }

    static func canReach(
        _ owner: TypeFacts,
        fromTypeNamed typeName: String,
        ownerType: String?,
        file: String,
        resolver: TypeOwnershipResolver
    ) -> Bool {
        let module = owner.key.module
        let resolved = resolver.aliases.resolve(typeName, ownerType: ownerType, file: file, module: module)
        if resolver.matchesOwnerType(resolved, owner: owner) {
            return true
        }
        var candidates = visibleTypes(named: resolved, file: file, resolver: resolver)
        let scoped = InheritanceScopeResolver.resolve(
            typeName,
            startScope: "",
            file: file,
            module: module,
            resolver: resolver
        )
        if let scopedType = scoped.type {
            candidates.append(scopedType)
        }
        guard !candidates.isEmpty else {
            return !TypeAliasPathResolver.isKnownBuiltinType(resolved) || !isClosed(owner)
        }
        return candidates.contains { canReach(owner, from: $0, resolver: resolver) }
    }

    static func canReach(_ owner: TypeFacts, from candidate: TypeFacts, resolver: TypeOwnershipResolver) -> Bool {
        if candidate.key == owner.key || resolver.isSubtype(candidate, of: owner) {
            return true
        }
        guard owner.isDeclaredInScan else {
            return !isClosed(owner) || !isClosed(candidate)
        }
        guard owner.kind == .classDecl else { return false }
        return canInherit(owner, candidate: candidate, resolver: resolver)
    }

    private static func isClosed(_ type: TypeFacts) -> Bool {
        type.isDeclaredInScan || TypeAliasPathResolver.isKnownBuiltinType(type.name)
    }

    private static func canInherit(
        _ owner: TypeFacts,
        candidate: TypeFacts,
        resolver: TypeOwnershipResolver
    ) -> Bool {
        guard candidate.isDeclaredInScan else { return !isClosed(candidate) }
        switch candidate.kind {
        case .protocolDecl: return true
        case .classDecl: return hasUnscannedSupertype(candidate, module: owner.key.module, resolver: resolver)
        default: return false
        }
    }

    private static func hasUnscannedSupertype(
        _ type: TypeFacts,
        module: String,
        resolver: TypeOwnershipResolver
    ) -> Bool {
        if type.localTypeScope != nil {
            return !type.inheritedTypes.isEmpty
        }
        var visited: Set<TypeKey> = [type.key]
        var queue = [type]
        while let current = queue.popLast() {
            for inherited in current.inheritedTypes {
                guard let superType = resolver.resolveInheritedSupertype(inherited, inType: current, module: module).type,
                      superType.isDeclaredInScan else {
                    return true
                }
                if visited.insert(superType.key).inserted {
                    queue.append(superType)
                }
            }
        }
        return false
    }

    private static func visibleTypes(
        named name: String,
        file: String,
        resolver: TypeOwnershipResolver
    ) -> [TypeFacts] {
        (resolver.typesByShortName[shortName(of: name)] ?? []).filter { type in
            guard type.name == name || type.name.hasSuffix(".\(name)") else { return false }
            return (type.key.privateFile == nil && type.localTypeScope == nil) || type.primarySpan.file == file
        }
    }
}

private struct InheritedCallIndex {
    private struct Caller {
        let type: TypeFacts
        let references: TypeMemberReferences
    }

    private let callersByFile: [String: [String: [Caller]]]

    init(project: ProjectFacts) {
        var files: Set<String> = []
        for type in project.types {
            for method in type.methods where method.signature.access.isPrivateSurface {
                files.insert(method.span.file)
            }
        }
        var index: [String: [String: [Caller]]] = [:]
        for type in project.types {
            for (file, references) in Self.referencesByFile(of: type) where files.contains(file) {
                let caller = Caller(type: type, references: references)
                for name in references.readMemberNames.union(references.calledMemberNames) {
                    index[file, default: [:]][name, default: []].append(caller)
                }
            }
        }
        self.callersByFile = index
    }

    private static func referencesByFile(of type: TypeFacts) -> [(file: String, references: TypeMemberReferences)] {
        let bodies = (type.methods + type.propertyAccessors).map { ($0.span.file, $0.usage.memberReferences) }
        let initializers = Set(type.allSpans.map(\.file)).map { ($0, type.initializerReferences) }
        return bodies + initializers
    }

    func hasCaller(of method: FunctionFacts, on owner: TypeFacts, ownership: TypeOwnershipResolver) -> Bool {
        (callersByFile[method.span.file]?[method.name] ?? []).contains { caller in
            let isNested = caller.type.name.hasPrefix("\(owner.name).")
            if isNested && ownership.shadows(method.name, in: caller.type, file: method.span.file) { return false }
            guard caller.type.key != owner.key,
                  (isNested && method.signature.isStatic)
                    || (method.signature.access == .fileprivate
                        && TypeRelation.canReach(owner, from: caller.type, resolver: ownership)) else {
                return false
            }
            return UnusedMethodEvaluator.callableReferencesMethod(
                caller.references,
                method: method,
                checkArity: !isNested,
                on: owner,
                ownership: ownership
            )
        }
    }
}

private struct PrivateFieldSiteLookup {
    private let localTypesByFile: [String: [TypeFacts]]
    private let sitesByFile: [String: [String: Set<CallSiteFact>]]
    private let ownership: TypeOwnershipResolver

    init(project: ProjectFacts) {
        self.localTypesByFile = Dictionary(grouping: project.types.filter { $0.localTypeScope != nil }) {
            $0.primarySpan.file
        }
        self.sitesByFile = Dictionary(
            project.files.map { ($0.path, $0.referencedMemberSites) },
            uniquingKeysWith: { first, _ in first }
        )
        self.ownership = TypeOwnershipResolver(project: project)
    }

    func hasRead(of name: String, field: FieldFacts, on owner: TypeFacts, inFile file: String) -> Bool {
        guard let sites = sitesByFile[file]?[name], let ranges = owner.declarationRangesByFile[file] else {
            return false
        }
        let shadows = SiteMatchContext.shadowedLocalRanges(for: owner, inFile: file, in: localTypesByFile[file] ?? [])
        return sites.contains { site in
            (field.isCallable || site.callSignature == nil)
                && (field.isStatic || site.receiverHint != .implicitMember)
                && ranges.contains { $0.contains(site.offset) }
                && !ShadowedRangeFilter.isExcluded(site, shadowedRanges: shadows)
                && !ReceiverCompatibilityChecker.isMismatchedExplicitReceiver(
                    site,
                    file: file,
                    owner: owner,
                    resolver: ownership
                )
        }
    }
}

private enum ReceiverCompatibilityChecker {
    static func isMismatchedExplicitReceiver(
        _ site: CallSiteFact,
        file: String,
        owner: TypeFacts,
        resolver: TypeOwnershipResolver
    ) -> Bool {
        if let explicitType = site.typeQualification ?? site.receiverTypeName {
            return !TypeRelation.canReach(owner, fromTypeNamed: explicitType, ownerType: nil, file: file, resolver: resolver)
        }
        guard case let .field(enclosing, name) = site.receiverHint, enclosing == owner.name,
              let type = owner.fields.first(where: { $0.name == name })?.typeName,
              !owner.genericParameterNames.contains(type) else { return false }
        return !isCompatibleReceiverType(type, for: owner, file: file, resolver: resolver)
    }

    static func isCompatibleReceiverType(
        _ typeName: String,
        for owner: TypeFacts,
        file: String,
        resolver: TypeOwnershipResolver
    ) -> Bool {
        TypeRelation.canReach(owner, fromTypeNamed: typeName, ownerType: owner.name, file: file, resolver: resolver)
    }

    static func isCompatibleStaticFirstArg(
        _ argType: String,
        paramType: String?,
        file: String,
        owner: TypeFacts,
        resolver: TypeOwnershipResolver
    ) -> Bool {
        guard let paramType else { return true }
        let resolvedArg = resolver.aliases.resolve(argType, ownerType: owner.name, file: file, module: owner.key.module)
        let resolvedParam = resolver.aliases.resolve(paramType, ownerType: owner.name, file: file, module: owner.key.module)
        if isDirectOrOpenTypeMatch(arg: resolvedArg, param: resolvedParam) {
            return true
        }
        if TypeAliasPathResolver.isKnownBuiltinType(resolvedParam) {
            return false
        }
        return matchesTargetType(
            resolvedArg: resolvedArg,
            resolvedParam: resolvedParam,
            file: file,
            owner: owner,
            resolver: resolver
        )
    }

    private static func isDirectOrOpenTypeMatch(arg: String, param: String) -> Bool {
        if param == "Self" || param == "Any" || param == "AnyObject" {
            return true
        }
        return arg == param || arg.hasSuffix(".\(param)") || param.hasSuffix(".\(arg)")
    }

    private static func matchesTargetType(
        resolvedArg: String,
        resolvedParam: String,
        file: String,
        owner: TypeFacts,
        resolver: TypeOwnershipResolver
    ) -> Bool {
        guard let targetType = resolver.resolveVisibleType(
            named: resolvedParam,
            enclosingName: resolver.enclosingPrefix(of: owner.name),
            inFile: file,
            module: owner.key.module
        ) else {
            return true
        }
        return targetType.kind == .protocolDecl
            || TypeRelation.canReach(targetType, fromTypeNamed: resolvedArg, ownerType: nil, file: file, resolver: resolver)
    }

    static func singleArgMatches(
        _ signature: CallSignature,
        argType: String,
        method: FunctionFacts,
        owner: TypeFacts,
        ownership: TypeOwnershipResolver
    ) -> Bool {
        guard method.signature.isStatic else {
            return isCompatibleReceiverType(argType, for: owner, file: method.span.file, resolver: ownership)
        }
        guard signature.labels.count == 1, let onlyLabel = signature.labels.first else {
            return true
        }
        let params = method.signature.parameters
        if signature.exactMatch {
            guard params.count == 1 else { return false }
            return isCompatibleStaticFirstArg(
                argType,
                paramType: params[0].typeName,
                file: method.span.file,
                owner: owner,
                resolver: ownership
            )
        }
        return params.indices.contains { index in
            matchesBindableStaticParam(
                at: index,
                in: params,
                label: onlyLabel,
                argType: argType,
                file: method.span.file,
                owner: owner,
                ownership: ownership
            )
        }
    }

    private static func matchesBindableStaticParam(
        at index: Int,
        in params: [ParameterFacts],
        label: CallArgumentLabel,
        argType: String,
        file: String,
        owner: TypeFacts,
        ownership: TypeOwnershipResolver
    ) -> Bool {
        let param = params[index]
        guard CallSignatureMatcher.labelMatches(label, param: param),
              params[..<index].allSatisfy(CallSignatureMatcher.isSkippable),
              params[(index + 1)...].allSatisfy(CallSignatureMatcher.isSkippable) else {
            return false
        }
        return isCompatibleStaticFirstArg(
            argType,
            paramType: param.typeName,
            file: file,
            owner: owner,
            resolver: ownership
        )
    }
}

private struct PrivateMethodCallLookup {
    let typeCallSitesByFile: [String: [String: Set<CallSiteFact>]]
    let memberSitesByFile: [String: [String: Set<CallSiteFact>]]
    let fallbackTypeCallsByFile: [String: Set<String>]
    let fallbackMembersByFile: [String: Set<String>]
    let inheritedCalls: InheritedCallIndex
    let ownership: TypeOwnershipResolver

    init(project: ProjectFacts) {
        var typeCalls: [String: [String: Set<CallSiteFact>]] = [:]
        var memberSites: [String: [String: Set<CallSiteFact>]] = [:]
        var fallbackTypeCalls: [String: Set<String>] = [:]
        var fallbackMembers: [String: Set<String>] = [:]
        for file in project.files {
            if typeCalls[file.path] == nil {
                typeCalls[file.path] = file.typeQualifiedCallSites
                memberSites[file.path] = file.referencedMemberSites
            } else {
                typeCalls[file.path]?.merge(file.typeQualifiedCallSites) { $0.union($1) }
                memberSites[file.path]?.merge(file.referencedMemberSites) { $0.union($1) }
            }
            if file.typeQualifiedCallSites.isEmpty && !file.typeQualifiedCalls.isEmpty {
                fallbackTypeCalls[file.path, default: []].formUnion(file.typeQualifiedCalls)
            }
            fallbackMembers[file.path, default: []].formUnion(file.referencedMemberNames)
        }
        let parsedPaths = Set(project.files.filter { $0.staticMutationSites != nil }.map(\.path))
        for (path, names) in project.referencedMembersByFile where !parsedPaths.contains(path) {
            fallbackMembers[path, default: []].formUnion(names)
        }
        self.typeCallSitesByFile = typeCalls
        self.memberSitesByFile = memberSites
        self.fallbackTypeCallsByFile = fallbackTypeCalls
        self.fallbackMembersByFile = fallbackMembers
        self.inheritedCalls = InheritedCallIndex(project: project)
        self.ownership = TypeOwnershipResolver(project: project)
    }

    func hasExternalTypeCall(
        _ qualified: String,
        inFile file: String,
        context: SiteMatchContext
    ) -> Bool {
        if let sites = typeCallSitesByFile[file]?[qualified], !sites.isEmpty {
            return hasMatchingSite(sites, context: context)
        }
        return fallbackTypeCallsByFile[file]?.contains(qualified) == true
    }

    func hasExternalMemberRef(
        _ name: String,
        inFile file: String,
        context: SiteMatchContext
    ) -> Bool {
        var context = context
        if context.method.signature.access == .private {
            guard let ranges = context.ownerType.declarationRangesByFile[file] else { return false }
            context.allowedRanges = ranges
            context.checkArity = true
        }
        if let sites = memberSitesByFile[file]?[name], !sites.isEmpty {
            return hasMatchingSite(sites, context: context)
        }
        return fallbackMembersByFile[file]?.contains(name) == true
    }

    private func hasMatchingSite(
        _ sites: Set<CallSiteFact>?,
        context: SiteMatchContext
    ) -> Bool {
        guard let sites, !sites.isEmpty else { return false }
        return sites.contains { siteMatches($0, context: context) }
    }

    private func siteMatches(_ site: CallSiteFact, context: SiteMatchContext) -> Bool {
        guard siteInScope(site, context: context) else { return false }
        guard context.checkArity else { return true }
        if site.isPartialInstanceApp && !context.method.signature.isStatic {
            return partialInstanceMatches(site, context: context)
        }
        if let curried = site.curriedSignature, !context.method.signature.isStatic {
            return curriedSiteMatches(site, curried: curried, context: context)
        }
        guard let callSignature = site.callSignature else { return true }
        return CallSignatureMatcher.matches(
            callSignature,
            for: context.method,
            owner: context.ownerType,
            ownership: ownership
        )
    }

    private func curriedSiteMatches(
        _ site: CallSiteFact,
        curried: CallSignature,
        context: SiteMatchContext
    ) -> Bool {
        if let argType = site.receiverTypeName,
           !ReceiverCompatibilityChecker.isCompatibleReceiverType(
               argType,
               for: context.ownerType,
               file: context.method.span.file,
               resolver: ownership
           ) {
            return false
        }
        guard SiteMatchContext.allowsCurried(
            literalKind: site.literalCurriedKind,
            curried: curried,
            for: context.method,
            on: context.ownerType
        ) else {
            return false
        }
        return CallSignatureMatcher.matches(
            curried,
            for: context.method,
            owner: context.ownerType,
            ownership: ownership
        )
    }

    private func partialInstanceMatches(_ site: CallSiteFact, context: SiteMatchContext) -> Bool {
        guard let argType = site.receiverTypeName else {
            return true
        }
        return ReceiverCompatibilityChecker.isCompatibleReceiverType(
            argType,
            for: context.ownerType,
            file: context.method.span.file,
            resolver: ownership
        )
    }

    private func siteInScope(_ site: CallSiteFact, context: SiteMatchContext) -> Bool {
        if site.receiverHint == .implicitMember && !context.method.signature.isStatic { return false }
        guard context.contains(site.offset) else { return false }
        if ReceiverCompatibilityChecker.isMismatchedExplicitReceiver(
            site,
            file: context.method.span.file,
            owner: context.ownerType,
            resolver: ownership
        ) {
            return false
        }
        return !ShadowedRangeFilter.isExcluded(site, shadowedRanges: context.shadowedRanges)
    }
}

private enum ShadowedRangeFilter {
    static func isExcluded(
        _ site: CallSiteFact,
        shadowedRanges: [ShadowedLocalRange]
    ) -> Bool {
        for shadowed in shadowedRanges where shadowed.range.contains(site.offset) {
            if let qualified = site.typeQualification {
                if rootTypeName(of: qualified) == shadowed.typeName {
                    return true
                }
            } else if let receiverName = site.receiverTypeName,
                      let origin = site.receiverOriginOffset,
                      rootTypeName(of: receiverName) == shadowed.typeName,
                      shadowed.range.contains(origin) {
                return true
            }
        }
        return false
    }

    private static func rootTypeName(of qualified: String) -> String {
        guard let dot = qualified.firstIndex(of: ".") else { return qualified }
        return String(qualified[..<dot])
    }
}

enum UnusedMethodEvaluator {
    static func evaluate(project: ProjectFacts, context: RuleContext) -> [Violation] {
        let lookup = PrivateMethodCallLookup(project: project)
        let localTypesByFile = Dictionary(grouping: project.types.filter { $0.localTypeScope != nil }) {
            $0.primarySpan.file
        }
        var violations: [Violation] = []

        for type in project.types {
            let protocolMethods = conformedProtocolMethods(for: type, in: project)
            let shortName = TypeRelation.shortName(of: type.name)
            var shadowedRangesByFile: [String: [ShadowedLocalRange]] = [:]
            for (methodIndex, method) in type.methods.enumerated() where isCheckablePrivateMethod(method) {
                if type.kind == .protocolDecl && !method.signature.hasBody { continue }
                let shadowedRanges = shadowedRangesByFile[method.span.file] ?? {
                    let computed = SiteMatchContext.shadowedLocalRanges(
                        for: type,
                        inFile: method.span.file,
                        in: localTypesByFile[method.span.file] ?? []
                    )
                    shadowedRangesByFile[method.span.file] = computed
                    return computed
                }()
                if !isPrivateMethodUsed(
                    method,
                    at: methodIndex,
                    on: type,
                    shortTypeName: shortName,
                    shadowedRanges: shadowedRanges,
                    protocolMethods: protocolMethods,
                    lookup: lookup
                ) {
                    violations.append(context.makeFunctionViolation(for: method, args: [method.name]))
                }
            }
        }
        return violations
    }

    private static func conformedProtocolMethods(
        for type: TypeFacts,
        in project: ProjectFacts
    ) -> Set<String> {
        var result: Set<String> = []
        for inherited in type.inheritedTypes {
            result.formUnion(
                resolveProtocolMethods(
                    for: inherited,
                    ownerQualifiedName: type.key.qualifiedName,
                    module: type.key.module,
                    in: project.protocolMethodsByProtocol
                )
            )
        }
        return result
    }

    private static func resolveProtocolMethods(
        for inherited: String,
        ownerQualifiedName: String,
        module: String,
        in protocolMethods: [ProtocolKey: Set<String>]
    ) -> Set<String> {
        var prefix = enclosingPrefix(of: ownerQualifiedName)
        while !prefix.isEmpty {
            let scopedKey = ProtocolKey(module: module, name: "\(prefix).\(inherited)")
            if let names = protocolMethods[scopedKey] {
                return names
            }
            prefix = enclosingPrefix(of: prefix)
        }
        if let direct = protocolMethods[ProtocolKey(module: module, name: inherited)] {
            return direct
        }
        let modulePrefix = "\(module)."
        if inherited.hasPrefix(modulePrefix) {
            let stripped = String(inherited.dropFirst(modulePrefix.count))
            return protocolMethods[ProtocolKey(module: module, name: stripped)] ?? []
        }
        return []
    }

    private static func enclosingPrefix(of qualifiedName: String) -> String {
        guard let dot = qualifiedName.lastIndex(of: ".") else {
            return ""
        }
        return String(qualifiedName[..<dot])
    }

    private static func isCheckablePrivateMethod(_ method: FunctionFacts) -> Bool {
        method.kind == .method
            && method.signature.access.isPrivateSurface
            && !method.signature.isOverride
    }

    private static func isPrivateMethodUsed(
        _ method: FunctionFacts,
        at methodIndex: Int,
        on type: TypeFacts,
        shortTypeName: String,
        shadowedRanges: [ShadowedLocalRange],
        protocolMethods: Set<String>,
        lookup: PrivateMethodCallLookup
    ) -> Bool {
        let hasOverloads = type.methods.count(where: { $0.name == method.name }) > 1
        if protocolMethods.contains(method.name)
            || isReferencedExternallyInType(
                method,
                excludingMethodAt: methodIndex,
                hasOverloads: hasOverloads,
                on: type,
                ownership: lookup.ownership
            ) {
            return true
        }
        let isFileprivate = method.signature.access == .fileprivate
        let allowedRanges = type.localTypeScope.map { [isFileprivate ? $0.enclosingBlockRange : $0.declarationRange] }
        let matchContext = SiteMatchContext(
            method: method,
            ownerType: type,
            allowedRanges: allowedRanges,
            excludedRanges: type.localTypeScope?.excludedSiblingRanges ?? [],
            shadowedRanges: shadowedRanges,
            checkArity: hasOverloads
        )
        if lookup.hasExternalTypeCall("\(type.name).\(method.name)", inFile: method.span.file, context: matchContext)
            || lookup.hasExternalTypeCall("\(shortTypeName).\(method.name)", inFile: method.span.file, context: matchContext) {
            return true
        }
        if lookup.inheritedCalls.hasCaller(of: method, on: type, ownership: lookup.ownership) {
            return true
        }
        return lookup.hasExternalMemberRef(method.name, inFile: method.span.file, context: matchContext)
    }

    private static func isReferencedExternallyInType(
        _ method: FunctionFacts,
        excludingMethodAt excludedIndex: Int,
        hasOverloads: Bool,
        on type: TypeFacts,
        ownership: TypeOwnershipResolver
    ) -> Bool {
        if callableReferencesMethod(
            type.initializerReferences,
            method: method,
            checkArity: hasOverloads,
            on: type,
            ownership: ownership
        ) {
            return true
        }
        for (index, other) in type.methods.enumerated() where index != excludedIndex {
            if callableReferencesMethod(
                other.usage.memberReferences,
                method: method,
                checkArity: hasOverloads,
                on: type,
                ownership: ownership
            ) {
                return true
            }
        }
        return type.propertyAccessors.contains { accessor in
            callableReferencesMethod(
                accessor.usage.memberReferences,
                method: method,
                checkArity: hasOverloads,
                on: type,
                ownership: ownership
            )
        }
    }

    fileprivate static func callableReferencesMethod(
        _ refs: TypeMemberReferences,
        method: FunctionFacts,
        checkArity: Bool,
        on type: TypeFacts,
        ownership: TypeOwnershipResolver
    ) -> Bool {
        if refs.readMemberNames.contains(method.name)
            || (!method.signature.isStatic && refs.partialInstanceMethodNames.contains(method.name)) {
            return true
        }
        guard refs.calledMemberNames.contains(method.name) else {
            return false
        }
        guard checkArity, refs.hasAnyRecordedSignatures(for: method.name) else {
            return true
        }
        let combined = candidateSignatures(from: refs, method: method, on: type)
        return combined.contains {
            CallSignatureMatcher.matches($0, for: method, owner: type, ownership: ownership)
        }
    }

    private static func candidateSignatures(
        from refs: TypeMemberReferences,
        method: FunctionFacts,
        on type: TypeFacts
    ) -> Set<CallSignature> {
        var combined = refs.calledMemberSignatures[method.name] ?? []
        if method.signature.isStatic {
            combined.formUnion(refs.curriedStaticMemberSignatures[method.name] ?? [])
            return combined
        }
        combined.formUnion(refs.curriedMemberSignatures[method.name] ?? [])
        for item in refs.literalCurriedMemberSignatures[method.name] ?? [] {
            if SiteMatchContext.allowsCurried(
                literalKind: item.literalKind,
                curried: item.signature,
                for: method,
                on: type
            ) {
                combined.insert(item.signature)
            }
        }
        return combined
    }

}

private enum CallSignatureMatcher {
    static func matches(
        _ signature: CallSignature,
        for method: FunctionFacts,
        owner: TypeFacts? = nil,
        ownership: TypeOwnershipResolver? = nil
    ) -> Bool {
        guard dispatchMatches(signature.dispatch, isStatic: method.signature.isStatic) else {
            return false
        }
        if let argType = signature.singleArgTypeName, let owner, let ownership {
            guard ReceiverCompatibilityChecker.singleArgMatches(
                signature,
                argType: argType,
                method: method,
                owner: owner,
                ownership: ownership
            ) else {
                return false
            }
        }
        if signature.exactMatch {
            return matchesExact(signature.labels, params: method.signature.parameters)
        }
        return matchLabels(signature.labels, params: method.signature.parameters)
    }

    private static func matchesExact(
        _ labels: [CallArgumentLabel],
        params: [ParameterFacts]
    ) -> Bool {
        guard labels.count == params.count else { return false }
        for (label, param) in zip(labels, params) where !labelMatches(label, param: param) {
            return false
        }
        return true
    }

    private static func dispatchMatches(_ dispatch: CallDispatchKind, isStatic: Bool) -> Bool {
        switch dispatch {
        case .any: true
        case .instance: !isStatic
        case .staticOnly: isStatic
        }
    }

    private static func matchLabels(
        _ labels: [CallArgumentLabel],
        params: [ParameterFacts]
    ) -> Bool {
        let paramCount = params.count
        let argCount = labels.count
        let stride = argCount + 1
        var dp = Array(repeating: false, count: (paramCount + 1) * stride)
        dp[paramCount * stride + argCount] = true
        for paramIndex in (0..<paramCount).reversed() {
            let param = params[paramIndex]
            let row = paramIndex * stride
            let nextRow = (paramIndex + 1) * stride
            dp[row + argCount] = isSkippable(param) && dp[nextRow + argCount]
            var variadicTail = false
            for argIndex in (0..<argCount).reversed() {
                if param.isVariadic {
                    if argIndex + 1 < argCount, isVariadicContinuation(labels[argIndex + 1], param: param) {
                        variadicTail = dp[nextRow + argIndex + 2] || variadicTail
                    } else {
                        variadicTail = false
                    }
                }
                dp[row + argIndex] = cellMatches(
                    param: param,
                    label: labels[argIndex],
                    skipMatch: dp[nextRow + argIndex],
                    stepMatch: dp[nextRow + argIndex + 1],
                    variadicTail: variadicTail
                )
            }
        }
        return dp[0]
    }

    private static func isVariadicContinuation(_ label: CallArgumentLabel, param: ParameterFacts) -> Bool {
        guard case .unlabeled(let requiresClosure) = label else {
            return false
        }
        return !requiresClosure || param.acceptsClosure
    }

    private static func cellMatches(
        param: ParameterFacts,
        label: CallArgumentLabel,
        skipMatch: Bool,
        stepMatch: Bool,
        variadicTail: Bool
    ) -> Bool {
        if isSkippable(param) && skipMatch {
            return true
        }
        guard labelMatches(label, param: param) else {
            return false
        }
        return stepMatch || (param.isVariadic && variadicTail)
    }

    static func isSkippable(_ param: ParameterFacts) -> Bool {
        param.hasDefaultValue || param.isVariadic
    }

    static func labelMatches(_ label: CallArgumentLabel, param: ParameterFacts) -> Bool {
        switch label {
        case .trailingClosure:
            return param.acceptsClosure
        case .unlabeled(let requiresClosure):
            return param.externalLabel == nil && (!requiresClosure || param.acceptsClosure)
        case .named(let name, let requiresClosure):
            return param.externalLabel == name && (!requiresClosure || param.acceptsClosure)
        }
    }
}

enum UnusedBindingEvaluator {
    private struct LocalLocationKey: Hashable {
        let name: String
        let line: Int
    }

    static func evaluateLocalVariables(function: FunctionFacts, context: RuleContext) -> [Violation] {
        let exceptions = parseExceptions(from: context.properties)
        let allowUnusedForeach = context.properties.bool("allow-unused-foreach-variables", default: false)
        var seen: Set<LocalLocationKey> = []
        var violations: [Violation] = []

        for local in function.usage.locals {
            guard shouldReportLocal(
                local,
                exceptions: exceptions,
                allowUnusedForeach: allowUnusedForeach
            ) else {
                continue
            }
            let key = LocalLocationKey(name: local.name, line: local.line)
            guard seen.insert(key).inserted else { continue }
            let span = SourceSpan(file: function.span.file, beginLine: local.line, endLine: local.line, effectiveLines: 1)
            violations.append(context.makeFunctionViolation(for: function, span: span, args: [local.name]))
        }
        return violations
    }

    static func evaluateFormalParameters(function: FunctionFacts, context: RuleContext) -> [Violation] {
        guard function.signature.hasBody, !function.signature.isOverride else {
            return []
        }
        return function.usage.unreadParameters.compactMap { param in
            guard !param.isWildcard else { return nil }
            let span = SourceSpan(file: function.span.file, beginLine: param.line, endLine: param.line, effectiveLines: 1)
            return context.makeFunctionViolation(for: function, span: span, args: [param.name])
        }
    }

    private static func shouldReportLocal(
        _ local: LocalBindingFacts,
        exceptions: Set<String>,
        allowUnusedForeach: Bool
    ) -> Bool {
        guard !local.isRead else {
            return false
        }
        if exceptions.contains(local.name) {
            return false
        }
        if allowUnusedForeach && local.isLoopVariable {
            return false
        }
        return true
    }

    private static func parseExceptions(from properties: RuleProperties) -> Set<String> {
        let raw = properties.string("exceptions", default: "")
        var result: Set<String> = []
        for token in raw.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result.insert(trimmed)
            }
        }
        return result
    }
}
