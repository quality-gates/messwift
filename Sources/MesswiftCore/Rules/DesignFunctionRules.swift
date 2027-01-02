import Foundation

enum DesignFunctionRules {
    private static let exitFunctionNames: Set<String> = ["exit", "_exit", "abort"]
    private static let exitModules: Set<String> = ["Darwin", "Glibc", "Foundation", "UCrt"]
    private static let defaultUnwantedFunctions = "print,debugPrint,dump,NSLog"

    static let entries: [RuleEntry] = [
        exitExpression(),
        gotoStatement(),
        countInLoopExpression(),
        developmentCodeFragment(),
        emptyCatchBlock(),
    ]

    private static func exitExpression() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "ExitExpression",
            phpmdClass: #"PHPMD\Rule\Design\ExitExpression"#,
            defaultRuleSet: DesignRules.ruleSetName,
            priority: 1,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() contains an exit expression.",
                externalInfoURL: "https://phpmd.org/rules/design.html#exitexpression",
                description: "An exit expression within regular code is untestable and should be avoided.",
                since: "0.2"
            )
        )
        return RuleEntry(descriptor: descriptor, evaluator: .project { project, context in
            let typeMembers = callableMemberTable(in: project)
            return project.allFunctions.compactMap { function in
                let ownerMembers = function.ownerKey.flatMap { typeMembers[$0] } ?? [:]
                guard let call = function.usage.calls.first(where: { isExitCall($0, ownerMembers: ownerMembers) }) else {
                    return nil
                }
                let span = singleLineSpan(file: function.span.file, line: call.line)
                let noun = function.ownerType == nil ? "function" : "method"
                return context.makeFunctionViolation(for: function, span: span, args: [noun, function.name])
            }
        })
    }

    private static func gotoStatement() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "GotoStatement",
            phpmdClass: #"PHPMD\Rule\Design\GotoStatement"#,
            defaultRuleSet: DesignRules.ruleSetName,
            priority: 1,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() utilizes a goto statement.",
                externalInfoURL: "https://phpmd.org/rules/design.html#gotostatement",
                description: "Swift has no goto statement; this rule is kept for PHPMD ruleset compatibility.",
                since: "1.1.0"
            )
        )
        return RuleEntry(descriptor: descriptor, evaluator: .none)
    }

    private static func countInLoopExpression() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "CountInLoopExpression",
            phpmdClass: #"PHPMD\Rule\Design\CountInLoopExpression"#,
            defaultRuleSet: DesignRules.ruleSetName,
            priority: 2,
            documentation: RuleDocumentation(
                messageTemplate: "Avoid using {0}() function in {1} loops.",
                externalInfoURL: "https://phpmd.org/rules/design.html#countinloopexpression",
                description: "Using count in loop expressions repeats work on each iteration and is error-prone.",
                since: "2.7.0"
            )
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            function.usage.loopCountHits.map { hit in
                let span = singleLineSpan(file: function.span.file, line: hit.line)
                return context.makeFunctionViolation(
                    for: function,
                    span: span,
                    args: [hit.name, hit.loopKind]
                )
            }
        })
    }

    private static func developmentCodeFragment() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "DevelopmentCodeFragment",
            phpmdClass: #"PHPMD\Rule\Design\DevelopmentCodeFragment"#,
            defaultRuleSet: DesignRules.ruleSetName,
            priority: 2,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() calls the typical debug function {2}() which is mostly only used during development.",
                externalInfoURL: "https://phpmd.org/rules/design.html#developmentcodefragment",
                description: "Debug functions are normally only used during development and should not remain in production code.",
                since: "2.3.0"
            ),
            defaultProperties: RuleProperties([
                "unwanted-functions": defaultUnwantedFunctions,
                "ignore-namespaces": "false",
            ]),
            knownProperties: ["unwanted-functions", "ignore-namespaces"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .project { project, context in
            let names = DebugNames(properties: context.properties)
            guard !names.unwanted.isEmpty else { return [] }
            let typeMembers = callableMemberTable(in: project)
            return project.allFunctions.flatMap { function in
                evaluateDebugCalls(
                    in: function,
                    ownerMembers: function.ownerKey.flatMap { typeMembers[$0] } ?? [:],
                    names: names,
                    context: context
                )
            }
        })
    }

    private static func emptyCatchBlock() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "EmptyCatchBlock",
            phpmdClass: #"PHPMD\Rule\Design\EmptyCatchBlock"#,
            defaultRuleSet: DesignRules.ruleSetName,
            priority: 2,
            documentation: RuleDocumentation(
                messageTemplate: "Avoid empty catch blocks in {0}.",
                externalInfoURL: "https://phpmd.org/rules/design.html#emptycatchblock",
                description: "Empty catch blocks silently swallow errors instead of handling or propagating them.",
                since: "2.7.0"
            )
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            function.usage.emptyCatchLines.map { line in
                let span = singleLineSpan(file: function.span.file, line: line)
                return context.makeFunctionViolation(for: function, span: span, args: [function.name])
            }
        })
    }

    private enum MemberCallableKind {
        case zeroArgOnly
        case acceptsArguments
    }

    private static func callableMemberTable(in project: ProjectFacts) -> [TypeKey: [String: MemberCallableKind]] {
        var result: [TypeKey: [String: MemberCallableKind]] = [:]
        for type in project.types {
            var members: [String: MemberCallableKind] = [:]
            for method in type.methods {
                let kind: MemberCallableKind = method.signature.parameters.isEmpty ? .zeroArgOnly : .acceptsArguments
                if members[method.name] != .acceptsArguments {
                    members[method.name] = kind
                }
            }
            for field in type.fields where field.isCallable {
                members[field.name] = .acceptsArguments
            }
            result[type.key] = members
        }
        return result
    }

    private static func shadowsCall(_ call: CallFact, ownerMembers: [String: MemberCallableKind]) -> Bool {
        guard let kind = ownerMembers[call.name] else { return false }
        switch kind {
        case .acceptsArguments:
            return true
        case .zeroArgOnly:
            return call.argumentCount == 0
        }
    }

    private static func evaluateDebugCalls(
        in function: FunctionFacts,
        ownerMembers: [String: MemberCallableKind],
        names: DebugNames,
        context: RuleContext
    ) -> [Violation] {
        let noun = function.ownerType == nil ? "function" : "method"
        let image = function.ownerType.map { "\($0)::\(function.name)" } ?? function.name
        return function.usage.calls.compactMap { call in
            guard names.matches(call, ownerMembers: ownerMembers) else { return nil }
            let span = singleLineSpan(file: function.span.file, line: call.line)
            return context.makeFunctionViolation(for: function, span: span, args: [noun, image, call.name])
        }
    }

    private static func isExitCall(_ call: CallFact, ownerMembers: [String: MemberCallableKind]) -> Bool {
        guard !call.isSelfCall, !call.isShadowed, exitFunctionNames.contains(call.name) else {
            return false
        }
        guard case .path(let qualified) = call.target else { return false }
        if qualified == call.name {
            return !shadowsCall(call, ownerMembers: ownerMembers)
        }
        let suffix = ".\(call.name)"
        guard qualified.hasSuffix(suffix) else {
            return false
        }
        let prefix = String(qualified.dropLast(suffix.count))
        return exitModules.contains(prefix)
    }

    private struct DebugNames {
        let unwanted: Set<String>
        private let ignoreNamespaces: Bool
        private let maxReceiverBytes: [String: Int]
        private static let prefixes = ["swift.", "foundation."]

        init(properties: RuleProperties) {
            ignoreNamespaces = properties.bool("ignore-namespaces", default: false)
            let raw = properties.string("unwanted-functions", default: DesignFunctionRules.defaultUnwantedFunctions)
            var names: Set<String> = []
            var sizes: [String: Int] = [:]
            let moduleScalars = Self.prefixes.map(\.unicodeScalars.count).max() ?? 0
            for token in raw.split(separator: ",") {
                let name = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !name.isEmpty else { continue }
                names.insert(name)
                if ignoreNamespaces, let dot = name.lastIndex(of: ".") {
                    let tail = String(name[name.index(after: dot)...])
                    if !tail.isEmpty { names.insert(tail) }
                }
                // A leading joiner in the identifier can share a character with the dot.
                if let dot = name.unicodeScalars.lastIndex(of: ".") {
                    let leaf = String(name.unicodeScalars[name.unicodeScalars.index(after: dot)...])
                    // Each input scalar needs at most four UTF-8 bytes. Lowercasing and
                    // canonical decomposition can expand a scalar, but cannot remove it.
                    let scalars = String(name[..<dot]).decomposedStringWithCanonicalMapping.unicodeScalars.count
                    sizes[leaf] = max(sizes[leaf, default: 0], 4 * (moduleScalars + scalars))
                }
            }
            unwanted = names
            maxReceiverBytes = sizes
        }

        func matches(_ call: CallFact, ownerMembers: [String: MemberCallableKind]) -> Bool {
            guard !call.isShadowed else { return false }
            if case .path(call.name) = call.target, shadowsCall(call, ownerMembers: ownerMembers) {
                return false
            }
            if ignoreNamespaces && unwanted.contains(call.name.lowercased()) { return true }
            if case .expression(let bytes, _) = call.target,
               bytes.count > maxReceiverBytes[call.name.lowercased(), default: 0] {
                return false
            }
            return matchesQualified(call.qualifiedName.lowercased())
        }

        private func matchesQualified(_ name: String) -> Bool {
            if unwanted.contains(name) { return true }
            for prefix in Self.prefixes where name.hasPrefix(prefix) {
                if unwanted.contains(String(name.dropFirst(prefix.count))) { return true }
            }
            return false
        }
    }

    private static func singleLineSpan(file: String, line: Int) -> SourceSpan {
        SourceSpan(file: file, beginLine: line, endLine: line, effectiveLines: 1)
    }
}
