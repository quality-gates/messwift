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

private struct ScopedWarning: Hashable {
    let ruleName: String
    let message: String
}

private struct RuleFilter: Hashable {
    let wantRule: String?
    let excludes: Set<String>

    static let all = RuleFilter(wantRule: nil, excludes: [])

    func allows(_ ruleName: String) -> Bool {
        if let wantRule, ruleName != wantRule {
            return false
        }
        return !excludes.contains(ruleName)
    }

    func tracksTarget(_ targetRule: String, refExcludes: Set<String>) -> Bool {
        guard !refExcludes.contains(targetRule) else {
            return false
        }
        return wantRule == nil || wantRule == targetRule
    }

    func narrowed(targetRule: String?, refExcludes: Set<String>) -> RuleFilter? {
        if let targetRule {
            guard allows(targetRule), !refExcludes.contains(targetRule) else {
                return nil
            }
            return RuleFilter(wantRule: targetRule, excludes: [])
        }
        let combinedExcludes = excludes.union(refExcludes)
        if let wantRule, combinedExcludes.contains(wantRule) {
            return nil
        }
        return RuleFilter(wantRule: wantRule, excludes: combinedExcludes)
    }
}

private struct ExpandedRuleset {
    var candidates: [RuleCandidate] = []
    var knownRuleNames: Set<String> = []
    var reachableRules: Set<String> = []
    var excludePatterns: [String] = []
    var warnings: [ScopedWarning] = []

    static func deduplicateWarnings(_ items: [ScopedWarning]) -> [ScopedWarning] {
        var seen: Set<ScopedWarning> = []
        var result: [ScopedWarning] = []
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    static func deduplicatePatterns(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}

private struct ExpansionMemo {
    private struct MemoEntry {
        let wantRule: String?
        let relevantExcludes: Set<String>
        let reachableRules: Set<String>
        let result: ExpandedRuleset
    }

    private var entriesBySource: [String: [MemoEntry]] = [:]

    func lookup(sourceKey: String, filter: RuleFilter) -> ExpandedRuleset? {
        guard let entries = entriesBySource[sourceKey] else { return nil }
        for entry in entries {
            if entry.wantRule == filter.wantRule
                && filter.excludes.intersection(entry.reachableRules) == entry.relevantExcludes {
                return entry.result
            }
        }
        return nil
    }

    mutating func store(_ result: ExpandedRuleset, for sourceKey: String, filter: RuleFilter) {
        let entry = MemoEntry(
            wantRule: filter.wantRule,
            relevantExcludes: filter.excludes.intersection(result.reachableRules),
            reachableRules: result.reachableRules,
            result: result
        )
        entriesBySource[sourceKey, default: []].append(entry)
    }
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
    private var memo = ExpansionMemo()

    init(options: RulesetLoadOptions) {
        self.options = options
    }

    mutating func loadTopLevel(_ token: String) throws {
        let target = try RulesetResolver.resolveTarget(token, fromDir: "")
        let filter = RuleFilter(wantRule: target.ruleName, excludes: [])
        let expanded = try expandRuleset(for: target, filter: filter)
        if let wantRule = target.ruleName, !expanded.knownRuleNames.contains(wantRule) {
            throw RulesetError.unknownRule(token)
        }
        candidates.append(contentsOf: expanded.candidates)
        excludePatterns.append(contentsOf: expanded.excludePatterns)
        recordWarnings(expanded.warnings)
    }

    func finalize() throws -> LoadedRuleSet {
        let merged = try RulesetMerger.merge(candidates)
        let filter = RuleSelectionFilter(options: options)
        let selection = filter.apply(to: merged)
        return LoadedRuleSet(
            rules: selection.rules,
            excludePatterns: ExpandedRuleset.deduplicatePatterns(excludePatterns),
            warnings: warnings + selection.warnings
        )
    }

    private mutating func expandRuleset(
        for target: RulesetTarget,
        filter: RuleFilter
    ) throws -> ExpandedRuleset {
        let source = try resolver.loadSource(for: target)
        if let cached = memo.lookup(sourceKey: source.key, filter: filter) {
            return cached
        }
        let result = try expandSource(target: target, filter: filter)
        memo.store(result, for: source.key, filter: filter)
        return result
    }

    private mutating func expandSource(
        target: RulesetTarget,
        filter: RuleFilter
    ) throws -> ExpandedRuleset {
        let source = try resolver.loadSource(for: target)
        try enter(source.key)
        defer { leave() }

        let dir = RulesetResolver.sourceDirectory(for: source.key)
        var collected = ExpandedRuleset()
        if filter.wantRule == nil {
            collected.excludePatterns.append(contentsOf: source.ruleset.excludePatterns)
        }
        for rule in source.ruleset.rules {
            try expandRule(
                rule,
                setName: source.ruleset.name,
                dir: dir,
                isBuiltin: target.isBuiltin,
                filter: filter,
                into: &collected
            )
        }
        let merged = try RulesetMerger.mergeCandidates(collected.candidates)
        return ExpandedRuleset(
            candidates: merged,
            knownRuleNames: collected.knownRuleNames,
            reachableRules: collected.reachableRules,
            excludePatterns: ExpandedRuleset.deduplicatePatterns(collected.excludePatterns),
            warnings: ExpandedRuleset.deduplicateWarnings(collected.warnings)
        )
    }

    private mutating func expandRule(
        _ rule: ParsedRule,
        setName: String,
        dir: String,
        isBuiltin: Bool,
        filter: RuleFilter,
        into collected: inout ExpandedRuleset
    ) throws {
        switch rule {
        case .reference(let refSpec):
            try expandReference(refSpec, dir: dir, filter: filter, into: &collected)
        case .definition(let defSpec):
            expandDefinition(defSpec, setName: setName, isBuiltin: isBuiltin, filter: filter, into: &collected)
        }
    }

    private func expandDefinition(
        _ defSpec: ParsedRuleDef,
        setName: String,
        isBuiltin: Bool,
        filter: RuleFilter,
        into collected: inout ExpandedRuleset
    ) {
        let ruleName = RuleCandidateBuilder.ruleName(for: defSpec)
        if let wantRule = filter.wantRule, ruleName != wantRule {
            return
        }
        collected.reachableRules.insert(ruleName)
        guard filter.allows(ruleName) else {
            return
        }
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
            collected.warnings.append(ScopedWarning(ruleName: built.ruleName, message: message))
        }
    }

    private mutating func expandReference(
        _ refSpec: ParsedRuleRef,
        dir: String,
        filter: RuleFilter,
        into collected: inout ExpandedRuleset
    ) throws {
        let target = try RulesetResolver.resolveTarget(refSpec.ref, fromDir: dir)
        if let targetRule = target.ruleName, filter.tracksTarget(targetRule, refExcludes: refSpec.excludes) {
            collected.reachableRules.insert(targetRule)
        }
        guard let childFilter = filter.narrowed(targetRule: target.ruleName, refExcludes: refSpec.excludes) else {
            return
        }
        let expanded = try expandRuleset(for: target, filter: childFilter)
        if let wantRule = target.ruleName, !expanded.knownRuleNames.contains(wantRule) {
            throw RulesetError.unknownRule(refSpec.ref)
        }

        collected.knownRuleNames.formUnion(expanded.knownRuleNames)
        if target.ruleName == nil {
            collected.reachableRules.formUnion(expanded.reachableRules.subtracting(refSpec.excludes))
            collected.excludePatterns.append(contentsOf: expanded.excludePatterns)
        }
        collected.warnings.append(contentsOf: expanded.warnings)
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
            let applied = RuleCandidateBuilder.applyOverride(
                overrideSpec,
                to: candidate,
                kind: importedKind
            )
            collected.candidates.append(applied.candidate)
            for message in applied.warnings {
                collected.warnings.append(ScopedWarning(ruleName: name, message: message))
            }
        }
    }

    private mutating func recordWarnings(_ items: [ScopedWarning]) {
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
