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
            var violations: [Violation] = []
            for file in project.files {
                let mutatedGlobals = project.mutatedGlobalsByModule[file.module] ?? []
                let mutatedStatics = project.mutatedStaticMembersByModule[file.module] ?? []
                for global in file.globals {
                    if shouldReportGlobal(
                        global,
                        in: file,
                        project: project,
                        reportImmutable: reportImmutable,
                        mutatedGlobals: mutatedGlobals,
                        mutatedStatics: mutatedStatics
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
        project: ProjectFacts,
        reportImmutable: Bool,
        mutatedGlobals: Set<String>,
        mutatedStatics: Set<String>
    ) -> Bool {
        if reportImmutable {
            return true
        }
        guard let owner = global.ownerType else {
            return mutatedGlobals.contains(global.name)
        }
        return StaticMutationEvaluator.isStaticMutated(
            global,
            owner: owner,
            in: file,
            project: project,
            fallbackMutatedStatics: mutatedStatics
        )
    }
}

private enum StaticMutationEvaluator {
    static func isStaticMutated(
        _ global: GlobalVarFacts,
        owner: String,
        in file: FileFacts,
        project: ProjectFacts,
        fallbackMutatedStatics: Set<String>
    ) -> Bool {
        if let localScope = global.localScope {
            guard let sites = file.staticMutationSites else {
                return fallbackMutatedStatics.contains("\(owner).\(global.name)")
            }
            return hasLocalStaticMutation(
                global,
                owner: owner,
                localScope: localScope,
                sites: sites,
                inFile: file.path,
                allTypes: project.types
            )
        }
        let trackedFiles = project.files.filter { $0.module == file.module && $0.staticMutationSites != nil }
        guard !trackedFiles.isEmpty else {
            return fallbackMutatedStatics.contains("\(owner).\(global.name)")
                || fallbackMutatedStatics.contains("Self.\(global.name)")
        }
        let moduleTypeNames = Set(
            project.types
                .filter { $0.key.module == file.module && $0.localTypeScope == nil }
                .map(\.name)
        )
        return trackedFiles.contains { candidateFile in
            hasNonLocalStaticMutation(
                owner: owner,
                memberName: global.name,
                sites: candidateFile.staticMutationSites ?? [],
                inFile: candidateFile.path,
                moduleTypeNames: moduleTypeNames,
                allTypes: project.types
            )
        }
    }

    private static func hasLocalStaticMutation(
        _ global: GlobalVarFacts,
        owner: String,
        localScope: LocalTypeScope,
        sites: [StaticMutationSite],
        inFile filePath: String,
        allTypes: [TypeFacts]
    ) -> Bool {
        let nestedShadows = nestedLocalShadows(inside: localScope, inFile: filePath, allTypes: allTypes)
        let localNames = Set(
            allTypes
                .filter { $0.primarySpan.file == filePath && $0.localTypeScope != nil }
                .map(\.name)
        )
        return sites.contains { site in
            site.memberName == global.name
                && isOffsetInLocalScope(site.offset, localScope: localScope)
                && !isShadowedByLocal(site: site, localShadows: nestedShadows)
                && resolveSiteOwner(site, knownTypeNames: localNames) == owner
        }
    }

    private static func nestedLocalShadows(
        inside localScope: LocalTypeScope,
        inFile filePath: String,
        allTypes: [TypeFacts]
    ) -> [(name: String, range: Range<Int>)] {
        allTypes.compactMap { other -> (name: String, range: Range<Int>)? in
            guard other.primarySpan.file == filePath,
                  let inner = other.localTypeScope,
                  inner.enclosingBlockRange != localScope.enclosingBlockRange,
                  inner.shadowRange.lowerBound >= localScope.enclosingBlockRange.lowerBound,
                  inner.shadowRange.upperBound <= localScope.enclosingBlockRange.upperBound else {
                return nil
            }
            return (other.name, inner.shadowRange)
        }
    }

    private static func isOffsetInLocalScope(_ offset: Int, localScope: LocalTypeScope) -> Bool {
        localScope.enclosingBlockRange.contains(offset)
            && !localScope.excludedSiblingRanges.contains { $0.contains(offset) }
    }

    private static func hasNonLocalStaticMutation(
        owner: String,
        memberName: String,
        sites: [StaticMutationSite],
        inFile filePath: String,
        moduleTypeNames: Set<String>,
        allTypes: [TypeFacts]
    ) -> Bool {
        let localShadows = allTypes.compactMap { type -> (name: String, range: Range<Int>)? in
            guard type.primarySpan.file == filePath, let localScope = type.localTypeScope else {
                return nil
            }
            return (type.name, localScope.shadowRange)
        }
        return sites.contains { site in
            site.memberName == memberName
                && !isShadowedByLocal(site: site, localShadows: localShadows)
                && resolveSiteOwner(site, knownTypeNames: moduleTypeNames) == owner
        }
    }

    private static func isShadowedByLocal(
        site: StaticMutationSite,
        localShadows: [(name: String, range: Range<Int>)]
    ) -> Bool {
        guard let target = site.typePrefix ?? site.enclosingType else {
            return false
        }
        let root = target.split(separator: ".").first.map(String.init) ?? target
        return localShadows.contains { $0.name == root && $0.range.contains(site.offset) }
    }

    private static func resolveSiteOwner(
        _ site: StaticMutationSite,
        knownTypeNames: Set<String>
    ) -> String? {
        guard let prefix = site.typePrefix else {
            return site.enclosingType
        }
        if let enclosing = site.enclosingType {
            var current = enclosing
            while !current.isEmpty {
                let candidate = "\(current).\(prefix)"
                if knownTypeNames.contains(candidate) {
                    return candidate
                }
                guard let dot = current.lastIndex(of: ".") else { break }
                current = String(current[..<dot])
            }
        }
        return prefix
    }
}
