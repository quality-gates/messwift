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

private struct ExpansionMemoKey: Hashable {
    let sourceKey: String
    let filter: RuleFilter
}

private struct ExpandedRuleset {
    var candidates: [RuleCandidate] = []
    var knownRuleNames: Set<String> = []
    var warnings: [ScopedWarning] = []

    func filtered(by filter: RuleFilter) -> ExpandedRuleset {
        guard filter != .all else { return self }
        return ExpandedRuleset(
            candidates: candidates.filter { filter.allows($0.rule.descriptor.name) },
            knownRuleNames: knownRuleNames.filter { filter.allows($0) },
            warnings: warnings.filter { filter.allows($0.ruleName) }
        )
    }

    static func deduplicateWarnings(_ items: [ScopedWarning]) -> [ScopedWarning] {
        var seen: Set<ScopedWarning> = []
        var result: [ScopedWarning] = []
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}

private struct ExpansionMemo {
    private var scoped: [ExpansionMemoKey: ExpandedRuleset] = [:]
    private var unfiltered: [String: ExpandedRuleset] = [:]
    private var unfilteredFailed: Set<String> = []

    func lookup(sourceKey: String, filter: RuleFilter) -> ExpandedRuleset? {
        if let full = unfiltered[sourceKey] {
            return full.filtered(by: filter)
        }
        return scoped[ExpansionMemoKey(sourceKey: sourceKey, filter: filter)]
    }

    func canTryUnfiltered(sourceKey: String) -> Bool {
        unfiltered[sourceKey] == nil && !unfilteredFailed.contains(sourceKey)
    }

    mutating func storeUnfiltered(_ result: ExpandedRuleset, for sourceKey: String) {
        unfiltered[sourceKey] = result
    }

    mutating func markUnfilteredFailed(for sourceKey: String) {
        unfilteredFailed.insert(sourceKey)
    }

    mutating func storeScoped(_ result: ExpandedRuleset, for sourceKey: String, filter: RuleFilter) {
        scoped[ExpansionMemoKey(sourceKey: sourceKey, filter: filter)] = result
    }
}

private extension RulesetError {
    var isRecoverableByScoping: Bool {
        switch self {
        case .unknownRule, .conflictingOverrides, .conflictingDefinitions:
            return true
        case .unknownRuleset, .malformedXML, .invalidRootElement, .cyclicReference, .invalidPriority:
            return false
        }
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
        let source = try resolver.loadSource(for: target)
        excludePatterns.append(contentsOf: source.ruleset.excludePatterns)

        let filter = RuleFilter(wantRule: target.ruleName, excludes: [])
        let expanded = try expandRuleset(for: target, filter: filter)
        if let wantRule = target.ruleName, !expanded.knownRuleNames.contains(wantRule) {
            throw RulesetError.unknownRule(token)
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

    private mutating func expandRuleset(
        for target: RulesetTarget,
        filter: RuleFilter
    ) throws -> ExpandedRuleset {
        let source = try resolver.loadSource(for: target)
        if let cached = memo.lookup(sourceKey: source.key, filter: filter) {
            return cached
        }
        if filter == .all {
            let result = try expandSource(target: target, filter: .all)
            memo.storeUnfiltered(result, for: source.key)
            return result
        }
        if memo.canTryUnfiltered(sourceKey: source.key) {
            do {
                let unfiltered = try expandSource(target: target, filter: .all)
                memo.storeUnfiltered(unfiltered, for: source.key)
                return unfiltered.filtered(by: filter)
            } catch let error as RulesetError where error.isRecoverableByScoping {
                memo.markUnfilteredFailed(for: source.key)
            }
        }
        let result = try expandSource(target: target, filter: filter)
        memo.storeScoped(result, for: source.key, filter: filter)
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
        guard filter.allows(RuleCandidateBuilder.ruleName(for: defSpec)) else {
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
        guard let childFilter = filter.narrowed(targetRule: target.ruleName, refExcludes: refSpec.excludes) else {
            return
        }
        let expanded = try expandRuleset(for: target, filter: childFilter)
        if let wantRule = target.ruleName, !expanded.knownRuleNames.contains(wantRule) {
            throw RulesetError.unknownRule(refSpec.ref)
        }

        collected.knownRuleNames.formUnion(expanded.knownRuleNames)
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
