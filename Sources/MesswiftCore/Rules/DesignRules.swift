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

private struct FileDeclOffsetKey: Hashable {
    let file: String
    let declOffset: Int
}

private struct StaticMutationIndex {
    private let lookup: StaticTypeLookup
    private let mutatedByKey: Set<StaticMemberKey>
    private let untrackedMutatedByModule: [String: Set<String>]

    init(project: ProjectFacts) {
        let lookup = StaticTypeLookup(project: project)
        var resolvedKeys: Set<StaticMemberKey> = []
        var untracked: [String: Set<String>] = [:]
        for file in project.files {
            guard let sites = file.staticMutationSites else {
                untracked[file.module, default: []].formUnion(file.mutatedQualifiedMembers)
                continue
            }
            let localTypes = lookup.localTypesByFile[file.path] ?? []
            for site in sites {
                if let targetKey = lookup.resolveMutationOwner(site, in: file, localTypes: localTypes) {
                    resolvedKeys.insert(StaticMemberKey(ownerKey: targetKey, memberName: site.memberName))
                }
            }
        }
        for (module, names) in project.mutatedStaticMembersByModule where !names.isEmpty {
            if project.files.allSatisfy({ $0.module != module || $0.staticMutationSites == nil }) {
                untracked[module, default: []].formUnion(names)
            }
        }
        self.lookup = lookup
        self.mutatedByKey = resolvedKeys
        self.untrackedMutatedByModule = untracked
    }

    func isStaticMutated(_ global: GlobalVarFacts, owner: String, in file: FileFacts) -> Bool {
        let effectiveKey: TypeKey?
        if global.localScope != nil {
            effectiveKey = global.ownerKey
        } else {
            effectiveKey = lookup.pickNonLocal(named: owner, in: file) ?? global.ownerKey
        }
        if let key = effectiveKey,
           mutatedByKey.contains(StaticMemberKey(ownerKey: key, memberName: global.name)) {
            return true
        }
        let fallback = untrackedMutatedByModule[file.module] ?? []
        if global.localScope != nil {
            guard file.staticMutationSites == nil else { return false }
            return fallback.contains("\(owner).\(global.name)")
        }
        return fallback.contains("\(owner).\(global.name)")
            || fallback.contains("Self.\(global.name)")
    }
}

private struct StaticTypeLookup {
    let nonLocalByModuleAndName: [ModuleTypeNameKey: [TypeFacts]]
    let localTypesByFile: [String: [TypeFacts]]
    let localKeyByDeclOffset: [FileDeclOffsetKey: TypeKey]

    init(project: ProjectFacts) {
        var nonLocal: [ModuleTypeNameKey: [TypeFacts]] = [:]
        var localByFile: [String: [TypeFacts]] = [:]
        var localByOffset: [FileDeclOffsetKey: TypeKey] = [:]
        for type in project.types {
            if let localScope = type.localTypeScope {
                localByFile[type.primarySpan.file, default: []].append(type)
                let key = FileDeclOffsetKey(file: type.primarySpan.file, declOffset: localScope.declarationRange.lowerBound)
                localByOffset[key] = type.key
            } else {
                nonLocal[ModuleTypeNameKey(module: type.key.module, name: type.name), default: []].append(type)
            }
        }
        self.nonLocalByModuleAndName = nonLocal
        self.localTypesByFile = localByFile
        self.localKeyByDeclOffset = localByOffset
    }

    func resolveMutationOwner(
        _ site: StaticMutationSite,
        in file: FileFacts,
        localTypes: [TypeFacts]
    ) -> TypeKey? {
        guard let prefix = site.typePrefix else {
            return resolveLexicalEnclosingOwner(site, in: file)
        }
        if let localMatch = resolveLocalOwner(site: site, prefix: prefix, in: file, localTypes: localTypes) {
            return localMatch
        }
        return resolveNonLocalOwner(site: site, prefix: prefix, in: file)
    }

    private func resolveLexicalEnclosingOwner(
        _ site: StaticMutationSite,
        in file: FileFacts
    ) -> TypeKey? {
        if site.isInsideLocalType, let declOffset = site.enclosingDeclOffset {
            return localKeyByDeclOffset[FileDeclOffsetKey(file: file.path, declOffset: declOffset)]
        }
        guard let enclosing = site.enclosingType else { return nil }
        return pickNonLocal(named: enclosing, in: file)
    }

    private func resolveLocalOwner(
        site: StaticMutationSite,
        prefix: String,
        in file: FileFacts,
        localTypes: [TypeFacts]
    ) -> TypeKey? {
        guard !localTypes.isEmpty else { return nil }
        if site.isInsideLocalType,
           let declOffset = site.enclosingDeclOffset,
           let enclosingKey = localKeyByDeclOffset[FileDeclOffsetKey(file: file.path, declOffset: declOffset)],
           let nestedMatch = resolveNestedLocal(
               prefix: prefix,
               enclosingType: site.enclosingType,
               scopeID: enclosingKey.privateFile,
               localTypes: localTypes
           ) {
            return nestedMatch
        }
        return pickInnermostLocal(named: prefix, at: site.offset, localTypes: localTypes)
    }

    private func resolveNestedLocal(
        prefix: String,
        enclosingType: String?,
        scopeID: String?,
        localTypes: [TypeFacts]
    ) -> TypeKey? {
        guard let scopeID, let enclosing = enclosingType else { return nil }
        let sameScope = localTypes.filter { $0.key.privateFile == scopeID }
        var current = enclosing
        while !current.isEmpty {
            let candidate = "\(current).\(prefix)"
            if let hit = sameScope.first(where: { $0.name == candidate }) {
                return hit.key
            }
            guard let dot = current.lastIndex(of: ".") else { break }
            current = String(current[..<dot])
        }
        return nil
    }

    private func pickInnermostLocal(
        named name: String,
        at offset: Int,
        localTypes: [TypeFacts]
    ) -> TypeKey? {
        var best: (key: TypeKey, width: Int)?
        for type in localTypes where type.name == name {
            guard let scope = type.localTypeScope,
                  scope.enclosingBlockRange.contains(offset),
                  !scope.excludedSiblingRanges.contains(where: { $0.contains(offset) }) else {
                continue
            }
            let width = scope.shadowRange.upperBound - scope.shadowRange.lowerBound
            if best == nil || width < best!.width {
                best = (type.key, width)
            }
        }
        return best?.key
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
        let candidates = nonLocalByModuleAndName[ModuleTypeNameKey(module: file.module, name: name)] ?? []
        if let privateMatch = candidates.first(where: { $0.key.privateFile == file.path }) {
            return privateMatch.key
        }
        return candidates.first(where: { $0.key.privateFile == nil })?.key
    }
}
