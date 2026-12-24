import Foundation

public enum RulesetLoader {
    public static func load(
        spec: String,
        options: RulesetLoadOptions = RulesetLoadOptions()
    ) throws -> LoadedRuleSet {
        let tokens = spec
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var expander = RulesetExpander(options: options)
        for token in tokens {
            try expander.loadTopLevel(token)
        }
        return try expander.finalize()
    }
}

private struct ExpandedRuleset {
    var candidates: [RuleCandidate] = []
    var knownRuleNames: Set<String> = []
    var warnings: [(ruleName: String, message: String)] = []
}

private struct RulesetExpander {
    private let options: RulesetLoadOptions
    private var resolver = RulesetResolver()
    private var candidates: [RuleCandidate] = []
    private var excludePatterns: [String] = []
    private var warnings: [String] = []
    private var seenWarnings: Set<String> = []
    private var activeStack: [String] = []
    private var activeIndex: [String: Int] = [:]
    private var expandedMemo: [String: ExpandedRuleset] = [:]

    init(options: RulesetLoadOptions) {
        self.options = options
    }

    mutating func loadTopLevel(_ token: String) throws {
        let target = try RulesetResolver.resolveTarget(token, fromDir: "")
        let source = try resolver.loadSource(for: target)
        excludePatterns.append(contentsOf: source.ruleset.excludePatterns)

        let expanded = try expandRuleset(for: target)
        if let wantRule = target.ruleName {
            guard expanded.knownRuleNames.contains(wantRule) else {
                throw RulesetError.unknownRule(token)
            }
            candidates.append(contentsOf: expanded.candidates.filter {
                $0.rule.descriptor.name == wantRule
            })
            recordWarnings(expanded.warnings.filter { $0.ruleName == wantRule })
            return
        }
        candidates.append(contentsOf: expanded.candidates)
        recordWarnings(expanded.warnings)
    }

    func finalize() throws -> LoadedRuleSet {
        let merged = try RulesetMerger.merge(candidates)
        let filter = RuleSelectionFilter(options: options)
        let selection = filter.apply(to: merged)
        return LoadedRuleSet(
            rules: selection.rules,
            excludePatterns: excludePatterns,
            warnings: warnings + selection.warnings
        )
    }

    private mutating func expandRuleset(for target: RulesetTarget) throws -> ExpandedRuleset {
        let source = try resolver.loadSource(for: target)
        if let cached = expandedMemo[source.key] {
            return cached
        }
        try enter(source.key)
        defer { leave() }

        let dir = RulesetResolver.sourceDirectory(for: source.key)
        let isBuiltin = target.isBuiltin
        var collected = ExpandedRuleset()
        for rule in source.ruleset.rules {
            try expandRule(
                rule,
                setName: source.ruleset.name,
                dir: dir,
                isBuiltin: isBuiltin,
                into: &collected
            )
        }
        let merged = try RulesetMerger.mergeCandidates(collected.candidates)
        let result = ExpandedRuleset(
            candidates: merged,
            knownRuleNames: collected.knownRuleNames,
            warnings: collected.warnings
        )
        expandedMemo[source.key] = result
        return result
    }

    private mutating func expandRule(
        _ rule: ParsedRule,
        setName: String,
        dir: String,
        isBuiltin: Bool,
        into collected: inout ExpandedRuleset
    ) throws {
        switch rule {
        case .reference(let refSpec):
            try expandReference(refSpec, dir: dir, into: &collected)
        case .definition(let defSpec):
            expandDefinition(defSpec, setName: setName, isBuiltin: isBuiltin, into: &collected)
        }
    }

    private func expandDefinition(
        _ defSpec: ParsedRuleDef,
        setName: String,
        isBuiltin: Bool,
        into collected: inout ExpandedRuleset
    ) {
        let kind: RuleCandidateKind = isBuiltin ? .inherited : .definition
        let built = RuleCandidateBuilder.build(
            from: defSpec,
            setName: setName,
            kind: kind,
            verbose: options.verbose
        )
        collected.knownRuleNames.insert(built.ruleName)
        if let candidate = built.candidate {
            collected.candidates.append(candidate)
        }
        for message in built.warnings {
            collected.warnings.append((ruleName: built.ruleName, message: message))
        }
    }

    private mutating func expandReference(
        _ refSpec: ParsedRuleRef,
        dir: String,
        into collected: inout ExpandedRuleset
    ) throws {
        let target = try RulesetResolver.resolveTarget(refSpec.ref, fromDir: dir)
        let expanded = try expandRuleset(for: target)
        if let wantRule = target.ruleName, !expanded.knownRuleNames.contains(wantRule) {
            throw RulesetError.unknownRule(refSpec.ref)
        }

        for name in expanded.knownRuleNames
        where matchesSelection(name: name, wantRule: target.ruleName, excludes: refSpec.excludes) {
            collected.knownRuleNames.insert(name)
        }
        for item in expanded.warnings
        where matchesSelection(name: item.ruleName, wantRule: target.ruleName, excludes: refSpec.excludes) {
            collected.warnings.append(item)
        }
        appendImportedCandidates(
            expanded.candidates,
            refSpec: refSpec,
            targetRule: target.ruleName,
            into: &collected
        )
    }

    private func appendImportedCandidates(
        _ imported: [RuleCandidate],
        refSpec: ParsedRuleRef,
        targetRule: String?,
        into collected: inout ExpandedRuleset
    ) {
        let importedKind: RuleCandidateKind =
            targetRule != nil && (!refSpec.overrideSpec.isEmpty || !refSpec.excludes.isEmpty)
            ? .override
            : .inherited
        let overrideSpec = targetRule == nil ? .empty : refSpec.overrideSpec
        for candidate in imported {
            let name = candidate.rule.descriptor.name
            guard matchesSelection(name: name, wantRule: targetRule, excludes: refSpec.excludes) else {
                continue
            }
            let applied = RuleCandidateBuilder.applyOverride(
                overrideSpec,
                to: candidate,
                kind: importedKind
            )
            collected.candidates.append(applied.candidate)
            for message in applied.warnings {
                collected.warnings.append((ruleName: name, message: message))
            }
        }
    }

    private func matchesSelection(name: String, wantRule: String?, excludes: Set<String>) -> Bool {
        if let wantRule, name != wantRule {
            return false
        }
        return !excludes.contains(name)
    }

    private mutating func recordWarnings(_ items: [(ruleName: String, message: String)]) {
        for item in items where seenWarnings.insert(item.message).inserted {
            warnings.append(item.message)
        }
    }

    private mutating func enter(_ key: String) throws {
        if let start = activeIndex[key] {
            let cycle = Array(activeStack[start...]) + [key]
            throw RulesetError.cyclicReference(cycle)
        }
        activeIndex[key] = activeStack.count
        activeStack.append(key)
    }

    private mutating func leave() {
        guard let last = activeStack.popLast() else { return }
        activeIndex.removeValue(forKey: last)
    }
}
