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
    public static let allEntries: [RuleEntry] =
        CodeSizeRules.allEntries + DesignRules.allEntries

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
        switch rulesetName.lowercased() {
        case "codesize", "code size rules":
            return CodeSizeRules.defaultRules
        case "design", "design rules":
            return DesignRules.defaultRules
        default:
            return []
        }
    }
}
