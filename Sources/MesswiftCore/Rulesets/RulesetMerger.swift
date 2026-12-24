enum RuleCandidateKind: Hashable {
    case inherited
    case definition
    case override
}

struct RuleCandidate {
    let rule: ConfiguredRule
    let phpmdClass: String
    let kind: RuleCandidateKind
}

enum RuleCandidateBuilder {
    struct BuildResult {
        let ruleName: String
        let candidate: RuleCandidate?
        let warnings: [String]
    }

    static func build(
        from definition: ParsedRuleDef,
        setName: String,
        kind: RuleCandidateKind,
        verbose: Bool
    ) -> BuildResult {
        let entry = RuleCatalog.entry(named: definition.phpmdClass)
        let ruleName = resolveRuleName(definition: definition, entry: entry)
        let priority = definition.priority ?? 3

        guard let entry else {
            let warnings = verbose
                ? ["skipping unimplemented rule \(ruleName) (\(definition.phpmdClass))"]
                : []
            return BuildResult(ruleName: ruleName, candidate: nil, warnings: warnings)
        }

        let ruleSetName = effectiveRuleSetName(definition: definition, setName: setName, entry: entry)
        let mergedProperties = mergeProperties(
            defaults: entry.descriptor.defaultProperties,
            overrides: definition.properties
        )
        let descriptor = buildDescriptor(
            entry: entry,
            definition: definition,
            name: ruleName,
            ruleSetName: ruleSetName
        )
        let configured = ConfiguredRule(
            descriptor: descriptor,
            ruleSetName: ruleSetName,
            priority: priority,
            properties: mergedProperties,
            evaluator: entry.evaluator
        )
        let warnings = unknownPropertyWarnings(
            ruleName: ruleName,
            known: entry.descriptor.knownProperties,
            properties: definition.properties
        )
        let candidate = RuleCandidate(rule: configured, phpmdClass: definition.phpmdClass, kind: kind)
        return BuildResult(ruleName: ruleName, candidate: candidate, warnings: warnings)
    }

    static func applyOverride(
        _ overrideSpec: ParsedRuleOverride,
        to candidate: RuleCandidate,
        kind: RuleCandidateKind
    ) -> (candidate: RuleCandidate, warnings: [String]) {
        let existing = candidate.rule
        let priority = overrideSpec.priority ?? existing.priority
        let properties = mergeProperties(
            defaults: existing.properties,
            overrides: overrideSpec.properties
        )
        let configured = ConfiguredRule(
            descriptor: existing.descriptor,
            ruleSetName: existing.ruleSetName,
            priority: priority,
            properties: properties,
            evaluator: existing.evaluator
        )
        let warnings = unknownPropertyWarnings(
            ruleName: configured.descriptor.name,
            known: configured.descriptor.knownProperties,
            properties: overrideSpec.properties
        )
        let updated = RuleCandidate(rule: configured, phpmdClass: candidate.phpmdClass, kind: kind)
        return (updated, warnings)
    }

    static func ruleName(for definition: ParsedRuleDef) -> String {
        resolveRuleName(definition: definition, entry: RuleCatalog.entry(named: definition.phpmdClass))
    }

    private static func resolveRuleName(definition: ParsedRuleDef, entry: RuleEntry?) -> String {
        if !definition.name.isEmpty {
            return definition.name
        }
        return entry?.descriptor.name ?? definition.phpmdClass
    }

    private static func effectiveRuleSetName(
        definition: ParsedRuleDef,
        setName: String,
        entry: RuleEntry
    ) -> String {
        if let explicit = definition.ruleSetName, !explicit.isEmpty {
            return explicit
        }
        if !setName.isEmpty {
            return setName
        }
        return entry.descriptor.defaultRuleSet
    }

    private static func buildDescriptor(
        entry: RuleEntry,
        definition: ParsedRuleDef,
        name: String,
        ruleSetName: String
    ) -> RuleDescriptor {
        let base = entry.descriptor
        let doc = definition.documentation
        let resolvedDoc = RuleDocumentation(
            messageTemplate: doc.messageTemplate.isEmpty ? base.messageTemplate : doc.messageTemplate,
            externalInfoURL: doc.externalInfoURL.isEmpty ? base.externalInfoURL : doc.externalInfoURL,
            description: doc.description.isEmpty ? base.description : doc.description,
            since: doc.since.isEmpty ? base.since : doc.since
        )
        return RuleDescriptor(
            name: name,
            phpmdClass: base.phpmdClass,
            defaultRuleSet: ruleSetName,
            priority: base.priority,
            documentation: resolvedDoc,
            defaultProperties: base.defaultProperties,
            knownProperties: base.knownProperties
        )
    }

    private static func mergeProperties(
        defaults: RuleProperties,
        overrides: [ParsedProperty]
    ) -> RuleProperties {
        var values = defaults.values
        for prop in overrides {
            values[prop.name] = prop.value
        }
        return RuleProperties(values)
    }

    private static func unknownPropertyWarnings(
        ruleName: String,
        known: Set<String>,
        properties: [ParsedProperty]
    ) -> [String] {
        var seen: Set<String> = []
        var unknown: [String] = []
        for prop in properties {
            guard !known.contains(prop.name), seen.insert(prop.name).inserted else {
                continue
            }
            unknown.append(prop.name)
        }
        return unknown.sorted().map { propName in
            "rule \(ruleName) has no property \"\(propName)\"; ignored"
        }
    }
}

struct RuleSelectionFilter {
    let options: RulesetLoadOptions

    init(options: RulesetLoadOptions) {
        self.options = options
    }

    func apply(to rules: [ConfiguredRule]) -> (rules: [ConfiguredRule], warnings: [String]) {
        let availableNames = Set(rules.map(\.descriptor.name))
        let selected = rules.filter { rule in
            withinPriority(rule.priority) && selects(rule.descriptor.name)
        }
        let warnings = collectWarnings(
            selectedCount: selected.count,
            availableNames: availableNames
        )
        return (selected, warnings)
    }

    private func withinPriority(_ priority: Int) -> Bool {
        if options.minPriority > 0 && priority > options.minPriority {
            return false
        }
        if options.maxPriority > 0 && priority < options.maxPriority {
            return false
        }
        return true
    }

    private func selects(_ name: String) -> Bool {
        if !options.enable.isEmpty && !options.enable.contains(name) {
            return false
        }
        return !options.disable.contains(name)
    }

    private func collectWarnings(selectedCount: Int, availableNames: Set<String>) -> [String] {
        guard !options.enable.isEmpty || !options.disable.isEmpty else {
            return []
        }
        var warnings: [String] = []
        if selectedCount == 0 {
            warnings.append("no rules selected (check --enable/--only/--disable)")
        }
        guard options.verbose else {
            return warnings
        }
        var seen: Set<String> = []
        for name in options.enable + options.disable {
            guard !availableNames.contains(name), seen.insert(name).inserted else {
                continue
            }
            warnings.append("no rule named \"\(name)\" (check --enable/--only/--disable)")
        }
        return warnings
    }
}

enum RulesetMerger {
    private struct SelectedSlot {
        var candidate: RuleCandidate
        let order: Int
    }

    static func merge(_ candidates: [RuleCandidate]) throws -> [ConfiguredRule] {
        try mergeCandidates(candidates).map(\.rule)
    }

    static func mergeCandidates(_ candidates: [RuleCandidate]) throws -> [RuleCandidate] {
        var selectedByName: [String: SelectedSlot] = [:]

        for (index, incoming) in candidates.enumerated() {
            let name = incoming.rule.descriptor.name
            guard var current = selectedByName[name] else {
                selectedByName[name] = SelectedSlot(candidate: incoming, order: index)
                continue
            }
            let winner = try mergePair(existing: current.candidate, incoming: incoming)
            current.candidate = winner
            selectedByName[name] = current
        }

        return selectedByName.values
            .sorted { $0.order < $1.order }
            .map(\.candidate)
    }

    private static func mergePair(
        existing: RuleCandidate,
        incoming: RuleCandidate
    ) throws -> RuleCandidate {
        if sameDefinition(existing, incoming) {
            if incoming.kind == .override && existing.kind != .override {
                return RuleCandidate(
                    rule: existing.rule,
                    phpmdClass: existing.phpmdClass,
                    kind: .override
                )
            }
            return existing
        }
        if existing.kind == .override {
            if incoming.kind == .override {
                throw RulesetError.conflictingOverrides(rule: existing.rule.descriptor.name)
            }
            return existing
        }
        if incoming.kind == .override {
            return incoming
        }
        if existing.kind == .definition && incoming.kind == .definition {
            throw RulesetError.conflictingDefinitions(rule: existing.rule.descriptor.name)
        }
        return existing
    }

    private static func sameDefinition(_ lhs: RuleCandidate, _ rhs: RuleCandidate) -> Bool {
        guard lhs.phpmdClass == rhs.phpmdClass,
              lhs.rule.priority == rhs.rule.priority,
              lhs.rule.properties == rhs.rule.properties else {
            return false
        }
        let left = lhs.rule.descriptor
        let right = rhs.rule.descriptor
        return left.name == right.name
            && left.messageTemplate == right.messageTemplate
            && left.externalInfoURL == right.externalInfoURL
            && left.description == right.description
            && left.since == right.since
    }
}
