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

private struct ExpansionRequest {
    let target: RulesetTarget
    let wantRule: String?
    let excluded: Set<String>
    let overrideSpec: ParsedRuleOverride
    let kind: RuleCandidateKind
}

private struct ExpansionMemoKey: Hashable {
    let locationKey: String
    let wantRule: String?
    let excluded: Set<String>
    let overrideSpec: ParsedRuleOverride
}

private struct RulesetExpander {
    private var resolver = RulesetResolver()
    private var filter: RuleSelectionFilter
    private var candidates: [RuleCandidate] = []
    private var excludePatterns: [String] = []
    private var warnings: [String] = []
    private var activeStack: [String] = []
    private var activeIndex: [String: Int] = [:]
    private var expandedMemo: [ExpansionMemoKey: Bool] = [:]

    init(options: RulesetLoadOptions) {
        self.filter = RuleSelectionFilter(options: options)
    }

    mutating func loadTopLevel(_ token: String) throws {
        let target = try RulesetResolver.resolveTarget(token, fromDir: "")
        let source = try resolver.loadSource(for: target)
        excludePatterns.append(contentsOf: source.ruleset.excludePatterns)

        let request = ExpansionRequest(
            target: target,
            wantRule: target.ruleName,
            excluded: [],
            overrideSpec: .empty,
            kind: .inherited
        )
        let found = try expandTarget(request, recordMemo: false)
        if target.ruleName != nil && !found {
            throw RulesetError.unknownRule(token)
        }
    }

    func finalize() throws -> LoadedRuleSet {
        let merged = try RulesetMerger.merge(candidates)
        let selectionWarnings = filter.collectWarnings(selectedCount: merged.count)
        return LoadedRuleSet(
            rules: merged,
            excludePatterns: excludePatterns,
            warnings: warnings + selectionWarnings
        )
    }

    private mutating func expandTarget(_ request: ExpansionRequest, recordMemo: Bool) throws -> Bool {
        let source = try resolver.loadSource(for: request.target)
        let memoKey = ExpansionMemoKey(
            locationKey: source.key,
            wantRule: request.wantRule,
            excluded: request.excluded,
            overrideSpec: request.wantRule == nil ? .empty : request.overrideSpec
        )
        if recordMemo, let previous = expandedMemo[memoKey] {
            return previous
        }
        try enter(source.key)
        defer { leave() }

        let dir = RulesetResolver.sourceDirectory(for: source.key)
        let found = try importRules(from: source.ruleset, dir: dir, request: request)
        if recordMemo {
            expandedMemo[memoKey] = found
        }
        return found
    }

    private mutating func importRules(
        from ruleset: ParsedRuleset,
        dir: String,
        request: ExpansionRequest
    ) throws -> Bool {
        var anyFound = false
        for rule in ruleset.rules {
            let found = try expandRule(
                rule,
                setName: ruleset.name,
                dir: dir,
                request: request
            )
            if found {
                anyFound = true
            }
        }
        return anyFound
    }

    private mutating func expandRule(
        _ rule: ParsedRule,
        setName: String,
        dir: String,
        request: ExpansionRequest
    ) throws -> Bool {
        switch rule {
        case .reference(let refSpec):
            return try expandReference(refSpec, dir: dir, parent: request)
        case .definition(let defSpec):
            return expandDefinition(defSpec, setName: setName, request: request)
        }
    }

    private mutating func expandReference(
        _ refSpec: ParsedRuleRef,
        dir: String,
        parent: ExpansionRequest
    ) throws -> Bool {
        let target = try RulesetResolver.resolveTarget(refSpec.ref, fromDir: dir)
        if let parentWant = parent.wantRule,
           let targetRule = target.ruleName,
           targetRule != parentWant {
            return false
        }
        let effectiveWant = target.ruleName ?? parent.wantRule
        let effectiveKind = Self.resolveChildKind(parent: parent, refSpec: refSpec, targetRule: target.ruleName)
        let effectiveOverride = Self.resolveChildOverride(parent: parent, refSpec: refSpec, wantRule: effectiveWant)
        let childRequest = ExpansionRequest(
            target: target,
            wantRule: effectiveWant,
            excluded: parent.excluded.union(refSpec.excludes),
            overrideSpec: effectiveOverride,
            kind: effectiveKind
        )
        let found = try expandTarget(childRequest, recordMemo: true)
        if parent.wantRule == nil && target.ruleName != nil && !found {
            throw RulesetError.unknownRule(refSpec.ref)
        }
        return found
    }

    private mutating func expandDefinition(
        _ defSpec: ParsedRuleDef,
        setName: String,
        request: ExpansionRequest
    ) -> Bool {
        if request.excluded.contains(defSpec.name) {
            return false
        }
        if let wantRule = request.wantRule, defSpec.name != wantRule {
            return false
        }
        let kind: RuleCandidateKind = activeStack.count == 1 && request.wantRule == nil
            ? .definition
            : request.kind
        let result = RuleCandidateBuilder.build(
            from: defSpec,
            setName: setName,
            overrideSpec: request.overrideSpec,
            kind: kind,
            filter: &filter
        )
        warnings.append(contentsOf: result.warnings)
        if let candidate = result.candidate {
            candidates.append(candidate)
        }
        return true
    }

    private static func resolveChildKind(
        parent: ExpansionRequest,
        refSpec: ParsedRuleRef,
        targetRule: String?
    ) -> RuleCandidateKind {
        if parent.kind == .override {
            return .override
        }
        if targetRule != nil && (!refSpec.overrideSpec.isEmpty || !refSpec.excludes.isEmpty) {
            return .override
        }
        return .inherited
    }

    private static func resolveChildOverride(
        parent: ExpansionRequest,
        refSpec: ParsedRuleRef,
        wantRule: String?
    ) -> ParsedRuleOverride {
        guard wantRule != nil else { return .empty }
        if !parent.overrideSpec.isEmpty {
            return parent.overrideSpec
        }
        return refSpec.overrideSpec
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
