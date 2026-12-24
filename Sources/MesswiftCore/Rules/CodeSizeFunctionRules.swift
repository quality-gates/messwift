enum CodeSizeFunctionRules {
    static let entries: [RuleEntry] = [
        cyclomaticComplexity(),
        npathComplexity(),
        excessiveMethodLength(),
        excessiveParameterList(),
        nestingDepth(),
        cognitiveComplexity(),
        excessiveReturnCount(),
    ]

    private static func cyclomaticComplexity() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "CyclomaticComplexity",
            phpmdClass: #"PHPMD\Rule\CyclomaticComplexity"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() has a Cyclomatic Complexity of {2}. The configured cyclomatic complexity threshold is {3}.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#cyclomaticcomplexity",
                description: "Complexity is determined by the number of decision points in a method plus one for the method entry.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties([
                "reportLevel": "10",
                "showClassesComplexity": "true",
                "showMethodsComplexity": "true",
            ]),
            knownProperties: ["reportLevel", "showClassesComplexity", "showMethodsComplexity"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            guard context.properties.bool("showMethodsComplexity", default: true) else {
                return []
            }
            let threshold = context.properties.int("reportLevel", default: 10)
            let value = CyclomaticMetrics.complexity(of: function.controlFlow)
            return evaluateThreshold(
                function: function,
                value: value,
                threshold: threshold,
                boundary: .atOrAbove,
                context: context
            )
        })
    }

    private static func npathComplexity() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "NPathComplexity",
            phpmdClass: #"PHPMD\Rule\Design\NpathComplexity"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() has an NPath complexity of {2}. The configured NPath complexity threshold is {3}.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#npathcomplexity",
                description: "The NPath complexity of a method is the number of acyclic execution paths through that method.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["minimum": "200"]),
            knownProperties: ["minimum"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            let threshold = context.properties.int("minimum", default: 200)
            let value = NPathMetrics.complexity(of: function.controlFlow)
            return evaluateThreshold(
                function: function,
                value: value,
                threshold: threshold,
                boundary: .atOrAbove,
                context: context
            )
        })
    }

    private static func excessiveMethodLength() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "ExcessiveMethodLength",
            phpmdClass: #"PHPMD\Rule\Design\LongMethod"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() has {2} lines of code. Current threshold is set to {3}. Avoid really long methods.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#excessivemethodlength",
                description: "Violations of this rule usually indicate that the method is doing too much.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties([
                "minimum": "100",
                "ignore-whitespace": "false",
            ]),
            knownProperties: ["minimum", "ignore-whitespace"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            let threshold = context.properties.int("minimum", default: 100)
            let ignoreWhitespace = context.properties.bool("ignore-whitespace", default: false)
            let value = ignoreWhitespace ? function.span.effectiveLines : function.span.physicalLines
            return evaluateThreshold(
                function: function,
                value: value,
                threshold: threshold,
                boundary: .atOrAbove,
                context: context
            )
        })
    }

    private static func excessiveParameterList() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "ExcessiveParameterList",
            phpmdClass: #"PHPMD\Rule\Design\LongParameterList"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1} has {2} parameters. Consider reducing the number of parameters to less than {3}.",
                externalInfoURL: "https://phpmd.org/rules/codesize.html#excessiveparameterlist",
                description: "Long parameter lists can indicate that a new object should be created to wrap the numerous parameters.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["minimum": "10"]),
            knownProperties: ["minimum"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            let threshold = context.properties.int("minimum", default: 10)
            let value = function.signature.parameters.count
            return evaluateThreshold(
                function: function,
                value: value,
                threshold: threshold,
                boundary: .atOrAbove,
                context: context
            )
        })
    }

    private static func nestingDepth() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "NestingDepth",
            phpmdClass: #"messwift\Rule\NestingDepth"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() has a nesting depth of {2}. The configured nesting depth threshold is {3}. Avoid deeply nested control flow.",
                externalInfoURL: "",
                description: "Flags functions whose deepest control-flow nesting exceeds the configured threshold.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["maxdepth": "5"]),
            knownProperties: ["maxdepth"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            let threshold = context.properties.int("maxdepth", default: 5)
            let value = NestingMetrics.depth(of: function.controlFlow)
            return evaluateThreshold(
                function: function,
                value: value,
                threshold: threshold,
                boundary: .above,
                context: context
            )
        })
    }

    private static func cognitiveComplexity() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "CognitiveComplexity",
            phpmdClass: #"messwift\Rule\CognitiveComplexity"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() has a cognitive complexity of {2}. The configured cognitive complexity threshold is {3}.",
                externalInfoURL: "",
                description: "Flags functions whose SonarSource cognitive complexity reaches or exceeds the configured threshold.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["reportLevel": "20"]),
            knownProperties: ["reportLevel"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            let threshold = context.properties.int("reportLevel", default: 20)
            let value = CognitiveMetrics.complexity(of: function.controlFlow)
            return evaluateThreshold(
                function: function,
                value: value,
                threshold: threshold,
                boundary: .atOrAbove,
                context: context
            )
        })
    }

    private static func excessiveReturnCount() -> RuleEntry {
        let descriptor = RuleDescriptor(
            name: "ExcessiveReturnCount",
            phpmdClass: #"messwift\Rule\ExcessiveReturnCount"#,
            defaultRuleSet: CodeSizeRules.ruleSetName,
            priority: 3,
            documentation: RuleDocumentation(
                messageTemplate: "The {0} {1}() has {2} return values. Consider reducing the number of results to less than {3}, or returning a struct.",
                externalInfoURL: "",
                description: "Flags functions returning more tuple elements than the configured threshold.",
                since: "0.1"
            ),
            defaultProperties: RuleProperties(["maxresults": "3"]),
            knownProperties: ["maxresults"]
        )
        return RuleEntry(descriptor: descriptor, evaluator: .function { function, context in
            let threshold = context.properties.int("maxresults", default: 3)
            let value = function.signature.returnCount
            return evaluateThreshold(
                function: function,
                value: value,
                threshold: threshold,
                boundary: .above,
                context: context
            )
        })
    }

    private static func evaluateThreshold(
        function: FunctionFacts,
        value: Int,
        threshold: Int,
        boundary: ThresholdBoundary,
        context: RuleContext
    ) -> [Violation] {
        guard boundary.isViolated(value: value, threshold: threshold) else {
            return []
        }
        let noun = function.ownerType == nil ? "function" : "method"
        let violation = context.makeFunctionViolation(
            for: function,
            args: [noun, function.name, "\(value)", "\(threshold)"]
        )
        return [violation]
    }
}
