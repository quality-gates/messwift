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
        let candidate: RuleCandidate?
        let warnings: [String]
    }

    static func build(
        from definition: ParsedRuleDef,
        setName: String,
        overrideSpec: ParsedRuleOverride,
        kind: RuleCandidateKind,
        filter: inout RuleSelectionFilter
    ) -> BuildResult {
        let entry = RuleCatalog.entry(named: definition.phpmdClass)
        let ruleName = resolveRuleName(definition: definition, entry: entry)
        let priority = overrideSpec.priority ?? definition.priority ?? 3

        guard let entry else {
            let warnings = filter.options.verbose
                ? ["skipping unimplemented rule \(ruleName) (\(definition.phpmdClass))"]
                : []
            return BuildResult(candidate: nil, warnings: warnings)
        }

        guard filter.withinPriority(priority) else {
            return BuildResult(candidate: nil, warnings: [])
        }
        filter.markLoaded(ruleName)

        guard filter.selects(ruleName) else {
            return BuildResult(candidate: nil, warnings: [])
        }

        let ruleSetName = effectiveRuleSetName(definition: definition, setName: setName, entry: entry)
        let mergedProperties = mergeProperties(
            defaults: entry.descriptor.defaultProperties,
            definition: definition.properties,
            overrideProps: overrideSpec.properties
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
        let checkedProps = overrideSpec.properties.isEmpty ? definition.properties : overrideSpec.properties
        let warnings = unknownPropertyWarnings(
            ruleName: ruleName,
            known: entry.descriptor.knownProperties,
            properties: checkedProps
        )
        let candidate = RuleCandidate(rule: configured, phpmdClass: definition.phpmdClass, kind: kind)
        return BuildResult(candidate: candidate, warnings: warnings)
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
        definition: [ParsedProperty],
        overrideProps: [ParsedProperty]
    ) -> RuleProperties {
        var values = defaults.values
        for prop in definition {
            values[prop.name] = prop.value
        }
        for prop in overrideProps {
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
    private var loadedNames: Set<String> = []

    init(options: RulesetLoadOptions) {
        self.options = options
    }

    func withinPriority(_ priority: Int) -> Bool {
        if options.minPriority > 0 && priority > options.minPriority {
            return false
        }
        if options.maxPriority > 0 && priority < options.maxPriority {
            return false
        }
        return true
    }

    func selects(_ name: String) -> Bool {
        if !options.enable.isEmpty && !options.enable.contains(name) {
            return false
        }
        return !options.disable.contains(name)
    }

    mutating func markLoaded(_ name: String) {
        loadedNames.insert(name)
    }

    func collectWarnings(selectedCount: Int) -> [String] {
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
            guard !loadedNames.contains(name), seen.insert(name).inserted else {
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
            .map(\.candidate.rule)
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
