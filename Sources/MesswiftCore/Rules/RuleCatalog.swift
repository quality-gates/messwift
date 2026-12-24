public struct RuleEntry: Sendable {
    public let descriptor: RuleDescriptor
    public let evaluator: RuleEvaluator

    public init(descriptor: RuleDescriptor, evaluator: RuleEvaluator) {
        self.descriptor = descriptor
        self.evaluator = evaluator
    }

    public func makeConfiguredRule(
        ruleSetName: String? = nil,
        priority: Int? = nil,
        propertyOverrides: RuleProperties = RuleProperties()
    ) -> ConfiguredRule {
        ConfiguredRule(
            descriptor: descriptor,
            ruleSetName: ruleSetName ?? descriptor.defaultRuleSet,
            priority: priority ?? descriptor.priority,
            properties: descriptor.defaultProperties.merging(propertyOverrides),
            evaluator: evaluator
        )
    }
}

public enum RuleCatalog {
    private enum BuiltinRuleset {
        case codesize
        case design
        case unusedcode
        case swift
        case opinionated
    }

    public static let builtinRulesetNames: [String] = [
        "codesize",
        "design",
        "opinionated",
        "swift",
        "unusedcode",
    ]

    private static let rulesetAliases: [String: BuiltinRuleset] = [
        "codesize": .codesize,
        "code size rules": .codesize,
        "design": .design,
        "design rules": .design,
        "unusedcode": .unusedcode,
        "unused code rules": .unusedcode,
        "swift": .swift,
        "swift rules": .swift,
        "opinionated": .opinionated,
        "opinionated rules": .opinionated,
    ]

    private static let opinionatedRuleNames: Set<String> = [
        "ExitExpression",
        "CountInLoopExpression",
        "GlobalVariable",
        "UnusedFormalParameter",
    ]

    public static let allEntries: [RuleEntry] =
        CodeSizeRules.allEntries + DesignRules.allEntries + UnusedCodeRules.allEntries

    public static let entriesByName: [String: RuleEntry] = Dictionary(
        uniqueKeysWithValues: allEntries.map { ($0.descriptor.name, $0) }
    )

    public static let entriesByPHPMDClass: [String: RuleEntry] = Dictionary(
        uniqueKeysWithValues: allEntries.map { ($0.descriptor.phpmdClass, $0) }
    )

    public static func entry(named identifier: String) -> RuleEntry? {
        entriesByName[identifier] ?? entriesByPHPMDClass[identifier]
    }

    public static func configuredRule(
        named identifier: String,
        propertyOverrides: RuleProperties = RuleProperties()
    ) -> ConfiguredRule? {
        entry(named: identifier)?.makeConfiguredRule(propertyOverrides: propertyOverrides)
    }

    public static func defaultRules(for rulesetName: String) -> [ConfiguredRule] {
        guard let preset = rulesetAliases[rulesetName.lowercased()] else {
            return []
        }
        switch preset {
        case .codesize:
            return CodeSizeRules.defaultRules
        case .design:
            return DesignRules.defaultRules
        case .unusedcode:
            return UnusedCodeRules.defaultRules
        case .swift:
            return allEntries
                .filter { !opinionatedRuleNames.contains($0.descriptor.name) }
                .map { $0.makeConfiguredRule() }
        case .opinionated:
            return allEntries
                .filter { opinionatedRuleNames.contains($0.descriptor.name) }
                .map { $0.makeConfiguredRule() }
        }
    }
}
