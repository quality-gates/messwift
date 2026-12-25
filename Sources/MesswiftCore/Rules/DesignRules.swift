public enum DesignRules {
    public static let ruleSetName = "Design Rules"

    public static let allEntries: [RuleEntry] =
        DesignFunctionRules.entries + DesignStructureRules.entries

    public static var defaultRules: [ConfiguredRule] {
        allEntries.map { $0.makeConfiguredRule() }
    }
}

enum DesignStructureRules {
    static let entries: [RuleEntry] = [
        couplingBetweenObjects(),
        globalVariable(),
        lackOfCohesionOfMethods(),
    ]

    private static func couplingBetweenObjects() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "CouplingBetweenObjects",
            phpmdClass: #"PHPMD\Rule\Design\CouplingBetweenObjects"#,
            defaultRuleSet: DesignRules.ruleSetName,
            priority: 2,
            documentation: RuleDocumentation(
                messageTemplate: "The class {0} has a coupling between objects value of {1}. Consider to reduce the number of dependencies under {2}.",
                externalInfoURL: "https://phpmd.org/rules/design.html#couplingbetweenobjects",
                description: "A type with too many dependencies has negative impacts on stability, maintainability, and understandability.",
                since: "1.1.0"
            ),
            defaultProperties: RuleProperties(["maximum": "13"]),
            knownProperties: ["maximum"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .type { type, context in
            guard type.kind != .protocolDecl else { return [] }
            let threshold = context.properties.int("maximum", default: 13)
            let value = type.coupledTypes.count
            guard ThresholdBoundary.atOrAbove.isViolated(value: value, threshold: threshold) else {
                return []
            }
            return [context.makeTypeViolation(for: type, args: [type.name, "\(value)", "\(threshold)"])]
        })
    }

    private static func globalVariable() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "GlobalVariable",
            phpmdClass: #"PHPMD\Rule\Design\GlobalVariable"#,
            defaultRuleSet: DesignRules.ruleSetName,
            priority: 2,
            documentation: RuleDocumentation(
                messageTemplate: "Avoid using the mutable global variable {0}.",
                externalInfoURL: "",
                description: "Mutable global and static variables introduce shared state that hurts testability and concurrency safety.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["report-immutable": "false"]),
            knownProperties: ["report-immutable"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .project { project, context in
            let reportImmutable = context.properties.bool("report-immutable", default: false)
            let mutationIndex = reportImmutable ? nil : StaticMutationIndex(project: project)
            var violations: [Violation] = []
            for file in project.files {
                let mutatedGlobals = project.mutatedGlobalsByModule[file.module] ?? []
                for global in file.globals {
                    if shouldReportGlobal(
                        global,
                        in: file,
                        reportImmutable: reportImmutable,
                        mutatedGlobals: mutatedGlobals,
                        mutationIndex: mutationIndex
                    ) {
                        let label = global.ownerType.map { "\($0).\(global.name)" } ?? global.name
                        violations.append(
                            context.makeFileViolation(
                                file: file.path,
                                packageName: file.module,
                                beginLine: global.line,
                                endLine: global.line,
                                args: [label]
                            )
                        )
                    }
                }
            }
            return violations
        })
    }

    private static func lackOfCohesionOfMethods() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "LackOfCohesionOfMethods",
            phpmdClass: #"PHPMD\Rule\Design\LackOfCohesionOfMethods"#,
            defaultRuleSet: DesignRules.ruleSetName,
            priority: 2,
            documentation: RuleDocumentation(
                messageTemplate: "The class {0} has a lack of cohesion of methods (LCOM4) value of {1}. Its methods form {1} groups that share no state; consider splitting it to keep the value at {2}.",
                externalInfoURL: "",
                description: "Types whose methods form disjoint groups that share no state bundle unrelated responsibilities.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["maximum": "1"]),
            knownProperties: ["maximum"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .type { type, context in
            guard type.kind != .protocolDecl else { return [] }
            let threshold = context.properties.int("maximum", default: 1)
            let value = CohesionMetrics.lcom4(of: type)
            guard ThresholdBoundary.above.isViolated(value: value, threshold: threshold) else {
                return []
            }
            return [context.makeTypeViolation(for: type, args: [type.name, "\(value)", "\(threshold)"])]
        })
    }

    private static func shouldReportGlobal(
        _ global: GlobalVarFacts,
        in file: FileFacts,
        reportImmutable: Bool,
        mutatedGlobals: Set<String>,
        mutationIndex: StaticMutationIndex?
    ) -> Bool {
        if reportImmutable {
            return true
        }
        guard let owner = global.ownerType else {
            return mutatedGlobals.contains(global.name)
        }
        return mutationIndex?.isStaticMutated(global, owner: owner, in: file) ?? false
    }
}

private struct StaticMemberKey: Hashable {
    let ownerKey: TypeKey
    let memberName: String
}

private struct ModuleTypeNameKey: Hashable {
    let module: String
    let name: String
}

private struct PrivateTypeNameKey: Hashable {
    let module: String
    let name: String
    let file: String
}

private struct FileTypeNameKey: Hashable {
    let file: String
    let name: String
}

private struct ScopeTypeNameKey: Hashable {
    let scopeID: String
    let name: String
}

private struct FileDeclOffsetKey: Hashable {
    let file: String
    let declOffset: Int
}

private struct StaticMutationIndex {
    private let lookup: StaticTypeLookup
    private let mutatedByKey: Set<StaticMemberKey>
    private let untrackedMutatedByFile: [String: Set<String>]
    private let untrackedMutatedByModule: [String: Set<String>]
    private let unresolvedParsedByModule: [String: Set<String>]

    init(project: ProjectFacts) {
        let lookup = StaticTypeLookup(project: project)
        var resolvedKeys: Set<StaticMemberKey> = []
        var untrackedFile: [String: Set<String>] = [:]
        var untrackedModule: [String: Set<String>] = [:]
        var unresolvedParsed: [String: Set<String>] = [:]
        var trackedModules: Set<String> = []
        for file in project.files {
            guard let sites = file.staticMutationSites else {
                untrackedFile[file.path, default: []].formUnion(file.mutatedQualifiedMembers)
                untrackedModule[file.module, default: []].formUnion(file.mutatedQualifiedMembers)
                continue
            }
            trackedModules.insert(file.module)
            for site in sites {
                let targetKeys = lookup.resolveMutationOwners(site, in: file)
                if targetKeys.isEmpty, let prefix = site.typePrefix {
                    Self.recordUnresolvedParsed(
                        prefix: prefix,
                        site: site,
                        module: file.module,
                        into: &unresolvedParsed
                    )
                } else {
                    for key in targetKeys {
                        resolvedKeys.insert(StaticMemberKey(ownerKey: key, memberName: site.memberName))
                    }
                }
            }
        }
        for (module, names) in project.mutatedStaticMembersByModule where !names.isEmpty && !trackedModules.contains(module) {
            untrackedModule[module, default: []].formUnion(names)
        }
        self.lookup = lookup
        self.mutatedByKey = resolvedKeys
        self.untrackedMutatedByFile = untrackedFile
        self.untrackedMutatedByModule = untrackedModule
        self.unresolvedParsedByModule = unresolvedParsed
    }

    func isStaticMutated(_ global: GlobalVarFacts, owner: String, in file: FileFacts) -> Bool {
        let effectiveKey = global.localScope != nil
            ? global.ownerKey
            : (lookup.pickNonLocal(named: owner, in: file) ?? global.ownerKey)
        if let key = effectiveKey,
           mutatedByKey.contains(StaticMemberKey(ownerKey: key, memberName: global.name)) {
            return true
        }
        return matchesFallbackMutation(global, owner: owner, effectiveKey: effectiveKey, in: file)
    }

    private func matchesFallbackMutation(
        _ global: GlobalVarFacts,
        owner: String,
        effectiveKey: TypeKey?,
        in file: FileFacts
    ) -> Bool {
        let target = "\(owner).\(global.name)"
        let selfTarget = "Self.\(global.name)"
        if global.localScope != nil {
            return file.staticMutationSites == nil && matchesFileFallback(target, selfTarget, in: file.path)
        }
        if effectiveKey?.privateFile != nil {
            return matchesFileFallback(target, selfTarget, in: file.path)
        }
        let moduleFallback = untrackedMutatedByModule[file.module] ?? []
        if (untrackedMutatedByFile[file.path]?.contains(selfTarget) == true) || moduleFallback.contains(target) {
            return true
        }
        guard effectiveKey == nil else { return false }
        return (unresolvedParsedByModule[file.module] ?? []).contains(target)
            || moduleFallback.contains(selfTarget)
    }

    private static func recordUnresolvedParsed(
        prefix: String,
        site: StaticMutationSite,
        module: String,
        into unresolved: inout [String: Set<String>]
    ) {
        let target = "\(prefix).\(site.memberName)"
        unresolved[module, default: []].insert(target)
        guard !site.isInsideLocalType, let enclosing = site.enclosingType, !enclosing.isEmpty else {
            return
        }
        var current = enclosing
        while !current.isEmpty {
            unresolved[module, default: []].insert("\(current).\(target)")
            guard let dot = current.lastIndex(of: ".") else { break }
            current = String(current[..<dot])
        }
    }

    private func matchesFileFallback(_ target: String, _ selfTarget: String, in path: String) -> Bool {
        guard let entries = untrackedMutatedByFile[path] else { return false }
        return entries.contains(target) || entries.contains(selfTarget)
    }
}

private struct LocalIntervalEntry {
    let type: TypeFacts
    let scope: LocalTypeScope
}

private struct LocalIntervalBucket {
    let entries: [LocalIntervalEntry]
    let parent: [Int?]

    init(types: [TypeFacts]) {
        let sorted = types.compactMap { type -> LocalIntervalEntry? in
            guard let scope = type.localTypeScope else { return nil }
            return LocalIntervalEntry(type: type, scope: scope)
        }.sorted { lhs, rhs in
            let lRange = lhs.scope.enclosingBlockRange
            let rRange = rhs.scope.enclosingBlockRange
            if lRange.lowerBound != rRange.lowerBound {
                return lRange.lowerBound < rRange.lowerBound
            }
            return lRange.upperBound > rRange.upperBound
        }
        var parentLinks = Array<Int?>(repeating: nil, count: sorted.count)
        var stack: [Int] = []
        for index in sorted.indices {
            let start = sorted[index].scope.enclosingBlockRange.lowerBound
            while let top = stack.last,
                  sorted[top].scope.enclosingBlockRange.upperBound <= start {
                stack.removeLast()
            }
            parentLinks[index] = stack.last
            stack.append(index)
        }
        self.entries = sorted
        self.parent = parentLinks
    }

    func pickInnermost(at offset: Int, containedIn enclosingDeclRange: Range<Int>?) -> [TypeKey] {
        guard var cursor = rightmostIndex(atOrBefore: offset) else {
            return []
        }
        var bestWidth: Int?
        var matches: [TypeKey] = []
        while true {
            let entry = entries[cursor]
            if let width = matchingScopeWidth(entry.scope, at: offset, containedIn: enclosingDeclRange) {
                if bestWidth == nil || width < bestWidth! {
                    bestWidth = width
                    matches = [entry.type.key]
                } else if width == bestWidth! {
                    matches.append(entry.type.key)
                }
            }
            guard let next = parent[cursor] else { break }
            cursor = next
        }
        return matches
    }

    private func rightmostIndex(atOrBefore offset: Int) -> Int? {
        var low = 0
        var high = entries.count - 1
        var answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            if entries[mid].scope.enclosingBlockRange.lowerBound <= offset {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    private func matchingScopeWidth(
        _ scope: LocalTypeScope,
        at offset: Int,
        containedIn enclosingDeclRange: Range<Int>?
    ) -> Int? {
        guard scope.enclosingBlockRange.contains(offset),
              !scope.excludedSiblingRanges.contains(where: { $0.contains(offset) }) else {
            return nil
        }
        if let bound = enclosingDeclRange,
           scope.enclosingBlockRange.lowerBound < bound.lowerBound
            || scope.enclosingBlockRange.upperBound > bound.upperBound {
            return nil
        }
        return scope.shadowRange.upperBound - scope.shadowRange.lowerBound
    }
}

private struct StaticTypeLookup {
    let privateNonLocalByKey: [PrivateTypeNameKey: TypeKey]
    let sharedNonLocalByKey: [ModuleTypeNameKey: TypeKey]
    let localBucketsByFileAndName: [FileTypeNameKey: LocalIntervalBucket]
    let localKeyByScopeAndName: [ScopeTypeNameKey: TypeKey]
    let localTypeByDeclOffset: [FileDeclOffsetKey: TypeFacts]

    init(project: ProjectFacts) {
        var privateNonLocal: [PrivateTypeNameKey: TypeKey] = [:]
        var sharedNonLocal: [ModuleTypeNameKey: TypeKey] = [:]
        var localByName: [FileTypeNameKey: [TypeFacts]] = [:]
        var localByScope: [ScopeTypeNameKey: TypeKey] = [:]
        var localByOffset: [FileDeclOffsetKey: TypeFacts] = [:]
        for type in project.types {
            if let localScope = type.localTypeScope {
                localByName[FileTypeNameKey(file: type.primarySpan.file, name: type.name), default: []].append(type)
                if let scopeID = type.key.privateFile {
                    localByScope[ScopeTypeNameKey(scopeID: scopeID, name: type.name)] = type.key
                }
                let offsetKey = FileDeclOffsetKey(file: type.primarySpan.file, declOffset: localScope.declarationRange.lowerBound)
                localByOffset[offsetKey] = type
            } else if let privateFile = type.key.privateFile {
                privateNonLocal[PrivateTypeNameKey(module: type.key.module, name: type.name, file: privateFile)] = type.key
            } else {
                sharedNonLocal[ModuleTypeNameKey(module: type.key.module, name: type.name)] = type.key
            }
        }
        self.privateNonLocalByKey = privateNonLocal
        self.sharedNonLocalByKey = sharedNonLocal
        self.localBucketsByFileAndName = localByName.mapValues { LocalIntervalBucket(types: $0) }
        self.localKeyByScopeAndName = localByScope
        self.localTypeByDeclOffset = localByOffset
    }

    func resolveMutationOwners(
        _ site: StaticMutationSite,
        in file: FileFacts
    ) -> [TypeKey] {
        guard let prefix = site.typePrefix else {
            return resolveLexicalEnclosingOwner(site, in: file).map { [$0] } ?? []
        }
        let localMatches = resolveLocalOwners(site: site, prefix: prefix, in: file)
        if !localMatches.isEmpty {
            return localMatches
        }
        return resolveNonLocalOwner(site: site, prefix: prefix, in: file).map { [$0] } ?? []
    }

    private func resolveLexicalEnclosingOwner(
        _ site: StaticMutationSite,
        in file: FileFacts
    ) -> TypeKey? {
        if site.isInsideLocalType, let declOffset = site.enclosingDeclOffset {
            return localTypeByDeclOffset[FileDeclOffsetKey(file: file.path, declOffset: declOffset)]?.key
        }
        guard let enclosing = site.enclosingType else { return nil }
        return pickNonLocal(named: enclosing, in: file)
    }

    private func resolveLocalOwners(
        site: StaticMutationSite,
        prefix: String,
        in file: FileFacts
    ) -> [TypeKey] {
        if site.isInsideLocalType,
           let declOffset = site.enclosingDeclOffset,
           let enclosingType = localTypeByDeclOffset[FileDeclOffsetKey(file: file.path, declOffset: declOffset)] {
            if let enclosingDeclRange = enclosingType.localTypeScope?.declarationRange {
                let innerLocals = pickInnermostLocals(
                    named: prefix,
                    at: site.offset,
                    inFile: file.path,
                    containedIn: enclosingDeclRange
                )
                if !innerLocals.isEmpty {
                    return innerLocals
                }
            }
            if let nestedMatch = resolveNestedLocal(
                prefix: prefix,
                enclosingType: site.enclosingType,
                scopeID: enclosingType.key.privateFile
            ) {
                return [nestedMatch]
            }
        }
        return pickInnermostLocals(named: prefix, at: site.offset, inFile: file.path, containedIn: nil)
    }

    private func resolveNestedLocal(
        prefix: String,
        enclosingType: String?,
        scopeID: String?
    ) -> TypeKey? {
        guard let scopeID, let enclosing = enclosingType else { return nil }
        var current = enclosing
        while !current.isEmpty {
            if let hit = localKeyByScopeAndName[ScopeTypeNameKey(scopeID: scopeID, name: "\(current).\(prefix)")] {
                return hit
            }
            guard let dot = current.lastIndex(of: ".") else { break }
            current = String(current[..<dot])
        }
        return nil
    }

    private func pickInnermostLocals(
        named name: String,
        at offset: Int,
        inFile file: String,
        containedIn enclosingDeclRange: Range<Int>?
    ) -> [TypeKey] {
        guard let bucket = localBucketsByFileAndName[FileTypeNameKey(file: file, name: name)] else {
            return []
        }
        return bucket.pickInnermost(at: offset, containedIn: enclosingDeclRange)
    }

    private func resolveNonLocalOwner(
        site: StaticMutationSite,
        prefix: String,
        in file: FileFacts
    ) -> TypeKey? {
        if !site.isInsideLocalType, let enclosing = site.enclosingType {
            var current = enclosing
            while !current.isEmpty {
                if let hit = pickNonLocal(named: "\(current).\(prefix)", in: file) {
                    return hit
                }
                guard let dot = current.lastIndex(of: ".") else { break }
                current = String(current[..<dot])
            }
        }
        return pickNonLocal(named: prefix, in: file)
    }

    func pickNonLocal(named name: String, in file: FileFacts) -> TypeKey? {
        if let privateMatch = privateNonLocalByKey[PrivateTypeNameKey(module: file.module, name: name, file: file.path)] {
            return privateMatch
        }
        return sharedNonLocalByKey[ModuleTypeNameKey(module: file.module, name: name)]
    }
}
