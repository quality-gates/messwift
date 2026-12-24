import Foundation

enum CodeSizeTypeRules {
    private static let defaultIgnorePattern = "(^(set|get|is|has|with))i"

    static let entries: [RuleEntry] = [
        excessiveClassLength(),
        excessivePublicCount(),
        tooManyFields(),
        tooManyMethods(),
        tooManyPublicMethods(),
        excessiveClassComplexity(),
    ]

    private static func excessiveClassLength() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "ExcessiveClassLength",
            phpmdClass: #"PHPMD\Rule\Design\LongClass"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The class {0} has {1} lines of code. Current threshold is {2}. Avoid really long classes.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#excessiveclasslength",
                description: "Long class declarations indicate that the type may be trying to do too much.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties([
                "minimum": "1000",
                "ignore-whitespace": "false",
            ]),
            knownProperties: ["minimum", "ignore-whitespace"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .type { type, context in
            let threshold = context.properties.int("minimum", default: 1000)
            let ignoreWhitespace = context.properties.bool("ignore-whitespace", default: false)
            let loc = type.allSpans.reduce(0) { total, span in
                total + (ignoreWhitespace ? span.effectiveLines : span.physicalLines)
            }
            guard ThresholdBoundary.atOrAbove.isViolated(value: loc, threshold: threshold) else {
                return []
            }
            return [context.makeTypeViolation(for: type, args: [type.name, "\(loc)", "\(threshold)"])]
        })
    }

    private static func excessivePublicCount() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "ExcessivePublicCount",
            phpmdClass: #"PHPMD\Rule\ExcessivePublicCount"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1} has {2} public methods and attributes. Consider reducing the number of public items to less than {3}.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#excessivepubliccount",
                description: "A large number of public methods and attributes declared in a type indicates it may need to be broken up.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["minimum": "45"]),
            knownProperties: ["minimum"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .type { type, context in
            guard type.kind != .protocolDecl else { return [] }
            let threshold = context.properties.int("minimum", default: 45)
            let publicFields = type.fields.filter { $0.access.isPublicSurface }.count
            let publicMethods = type.methods.filter { $0.signature.access.isPublicSurface }.count
            let publicSubscripts = type.subscriptAccessLevels.filter(\.isPublicSurface).count
            let count = publicFields + publicMethods + publicSubscripts
            guard ThresholdBoundary.atOrAbove.isViolated(value: count, threshold: threshold) else {
                return []
            }
            return [context.makeTypeViolation(for: type, args: [type.kind.rawValue, type.name, "\(count)", "\(threshold)"])]
        })
    }

    private static func tooManyFields() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "TooManyFields",
            phpmdClass: #"PHPMD\Rule\Design\TooManyFields"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1} has {2} fields. Consider redesigning {1} to keep the number of fields under {3}.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#toomanyfields",
                description: "Types that have too many stored fields could be redesigned to group related fields.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["maxfields": "15"]),
            knownProperties: ["maxfields"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .type { type, context in
            let threshold = context.properties.int("maxfields", default: 15)
            let count = type.fields.filter(\.isStored).count
            guard ThresholdBoundary.above.isViolated(value: count, threshold: threshold) else {
                return []
            }
            return [context.makeTypeViolation(for: type, args: [type.kind.rawValue, type.name, "\(count)", "\(threshold)"])]
        })
    }

    private static func tooManyMethods() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "TooManyMethods",
            phpmdClass: #"PHPMD\Rule\Design\TooManyMethods"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1} has {2} non-getter- and setter-methods. Consider refactoring {1} to keep number of methods under {3}.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#toomanymethods",
                description: "A type with too many methods is a candidate for refactoring into more focused objects.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties([
                "maxmethods": "25",
                "maxifacemethods": "10",
                "ignorepattern": defaultIgnorePattern,
            ]),
            knownProperties: ["maxmethods", "maxifacemethods", "ignorepattern"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .type { type, context in
            let threshold = type.kind == .protocolDecl
                ? context.properties.int("maxifacemethods", default: 10)
                : context.properties.int("maxmethods", default: 25)
            let count = countMatchingMethods(in: type, publicOnly: false, context: context)
            guard ThresholdBoundary.above.isViolated(value: count, threshold: threshold) else {
                return []
            }
            return [context.makeTypeViolation(for: type, args: [type.kind.rawValue, type.name, "\(count)", "\(threshold)"])]
        })
    }

    private static func tooManyPublicMethods() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "TooManyPublicMethods",
            phpmdClass: #"PHPMD\Rule\Design\TooManyPublicMethods"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1} has {2} public methods. Consider refactoring {1} to keep number of public methods under {3}.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#toomanypublicmethods",
                description: "A type with too many public methods exposes an overly broad surface area.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties([
                "maxmethods": "10",
                "ignorepattern": defaultIgnorePattern,
            ]),
            knownProperties: ["maxmethods", "ignorepattern"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .type { type, context in
            guard type.kind != .protocolDecl else { return [] }
            let threshold = context.properties.int("maxmethods", default: 10)
            let count = countMatchingMethods(in: type, publicOnly: true, context: context)
            guard ThresholdBoundary.above.isViolated(value: count, threshold: threshold) else {
                return []
            }
            return [context.makeTypeViolation(for: type, args: [type.kind.rawValue, type.name, "\(count)", "\(threshold)"])]
        })
    }

    private static func excessiveClassComplexity() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "ExcessiveClassComplexity",
            phpmdClass: #"PHPMD\Rule\Design\WeightedMethodCount"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The class {0} has an overall complexity of {1} which is very high. The configured complexity threshold is {2}.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#excessiveclasscomplexity",
                description: "The Weighted Method Count (WMC) of a type is the sum of cyclomatic complexities of all its methods.",
                since: "0.2.5"
            ),
            defaultProperties: RuleProperties(["maximum": "50"]),
            knownProperties: ["maximum"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .type { type, context in
            guard type.kind != .protocolDecl else { return [] }
            let threshold = context.properties.int("maximum", default: 50)
            let subscriptAccessors = type.propertyAccessors.filter { $0.kind == .subscriptDecl }
            let wmc = (type.methods + subscriptAccessors).reduce(0) {
                $0 + CyclomaticMetrics.complexity(of: $1.controlFlow)
            }
            guard ThresholdBoundary.atOrAbove.isViolated(value: wmc, threshold: threshold) else {
                return []
            }
            return [context.makeTypeViolation(for: type, args: [type.name, "\(wmc)", "\(threshold)"])]
        })
    }

    private static func countMatchingMethods(
        in type: TypeFacts,
        publicOnly: Bool,
        context: RuleContext
    ) -> Int {
        let pattern = context.properties.string("ignorepattern", default: defaultIgnorePattern)
        let ignoreRegex = PHPMDRegex.compile(pattern)
        let methodCount = type.methods.filter { method in
            let accessMatches = !publicOnly || method.signature.access.isPublicSurface
            return accessMatches && !isIgnoredName(method.name, by: ignoreRegex)
        }.count
        guard !isIgnoredName("subscript", by: ignoreRegex) else {
            return methodCount
        }
        let subscriptCount = publicOnly
            ? type.subscriptAccessLevels.filter(\.isPublicSurface).count
            : type.subscriptAccessLevels.count
        return methodCount + subscriptCount
    }

    private static func isIgnoredName(_ name: String, by regex: NSRegularExpression?) -> Bool {
        guard let regex else { return false }
        return PHPMDRegex.matches(regex, in: name)
    }
}
