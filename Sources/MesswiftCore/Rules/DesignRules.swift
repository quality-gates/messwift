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
        let qualifiedKey = "\(owner).\(global.name)"
        if let localScope = global.localScope {
            if !file.mutatedQualifiedMemberOffsets.isEmpty {
                let offsets = file.mutatedQualifiedMemberOffsets[qualifiedKey] ?? []
                return offsets.contains { offset in
                    localScope.enclosingBlockRange.contains(offset)
                        && !localScope.excludedSiblingRanges.contains { $0.contains(offset) }
                }
            }
            return mutatedStatics.contains(qualifiedKey)
        }
        return hasUnshadowedStaticMutation(
            qualifiedKey: qualifiedKey,
            owner: owner,
            in: project,
            module: file.module,
            mutatedStatics: mutatedStatics
        )
    }

    private static func hasUnshadowedStaticMutation(
        qualifiedKey: String,
        owner: String,
        in project: ProjectFacts,
        module: String,
        mutatedStatics: Set<String>
    ) -> Bool {
        let filesWithOffsets = project.files.filter {
            $0.module == module && !$0.mutatedQualifiedMemberOffsets.isEmpty
        }
        guard !filesWithOffsets.isEmpty else {
            return mutatedStatics.contains(qualifiedKey)
        }
        let ownerComponents = Set(owner.split(separator: ".").map(String.init))
        for file in filesWithOffsets {
            let offsets = file.mutatedQualifiedMemberOffsets[qualifiedKey] ?? []
            guard !offsets.isEmpty else { continue }
            let localShadowRanges = project.types.compactMap { type -> Range<Int>? in
                guard type.primarySpan.file == file.path,
                      ownerComponents.contains(type.name),
                      let localScope = type.localTypeScope else {
                    return nil
                }
                return localScope.shadowRange
            }
            if offsets.contains(where: { offset in !localShadowRanges.contains { $0.contains(offset) } }) {
                return true
            }
        }
        return false
    }
}
