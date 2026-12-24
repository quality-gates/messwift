public struct RulesetLoadOptions: Sendable, Hashable {
    public let minPriority: Int
    public let maxPriority: Int
    public let enable: [String]
    public let disable: [String]
    public let verbose: Bool

    public init(
        minPriority: Int = 0,
        maxPriority: Int = 0,
        enable: [String] = [],
        disable: [String] = [],
        verbose: Bool = false
    ) {
        self.minPriority = minPriority
        self.maxPriority = maxPriority
        self.enable = enable
        self.disable = disable
        self.verbose = verbose
    }
}

public struct LoadedRuleSet: Sendable {
    public let rules: [ConfiguredRule]
    public let excludePatterns: [String]
    public let warnings: [String]

    public init(
        rules: [ConfiguredRule],
        excludePatterns: [String] = [],
        warnings: [String] = []
    ) {
        self.rules = rules
        self.excludePatterns = excludePatterns
        self.warnings = warnings
    }
}

public enum RulesetError: Error, CustomStringConvertible, Sendable, Equatable {
    case unknownRuleset(String)
    case malformedXML(source: String, detail: String)
    case invalidRootElement(source: String, actual: String)
    case cyclicReference([String])
    case unknownRule(String)
    case conflictingOverrides(rule: String)
    case conflictingDefinitions(rule: String)
    case invalidPriority(rule: String, value: String)

    public var description: String {
        switch self {
        case .unknownRuleset(let identifier):
            return "Unknown ruleset or file \"\(identifier)\""
        case .malformedXML(let source, let detail):
            return "\(source): malformed XML: \(detail)"
        case .invalidRootElement(let source, let actual):
            return "\(source): expected <ruleset> root element, found <\(actual)>"
        case .cyclicReference(let cycle):
            return "Cyclic ruleset reference: \(cycle.joined(separator: " -> "))"
        case .unknownRule(let ref):
            return "Unknown rule \"\(ref)\""
        case .conflictingOverrides(let rule):
            return "Conflicting overrides for rule \"\(rule)\""
        case .conflictingDefinitions(let rule):
            return "Conflicting definitions for rule \"\(rule)\""
        case .invalidPriority(let rule, let value):
            return "Invalid priority \"\(value)\" for rule \"\(rule)\" (expected 1...5)"
        }
    }
}

struct ParsedProperty: Hashable {
    let name: String
    let value: String
}

struct ParsedRuleOverride: Hashable {
    let priority: Int?
    let properties: [ParsedProperty]

    static let empty = ParsedRuleOverride(priority: nil, properties: [])

    var isEmpty: Bool {
        priority == nil && properties.isEmpty
    }
}

struct ParsedRuleRef: Hashable {
    let ref: String
    let excludes: Set<String>
    let overrideSpec: ParsedRuleOverride
}

struct ParsedRuleDef: Hashable {
    let name: String
    let phpmdClass: String
    let ruleSetName: String?
    let documentation: RuleDocumentation
    let priority: Int?
    let properties: [ParsedProperty]
}

enum ParsedRule: Hashable {
    case reference(ParsedRuleRef)
    case definition(ParsedRuleDef)
}

struct ParsedRuleset: Hashable {
    let name: String
    let excludePatterns: [String]
    let rules: [ParsedRule]
}

enum RulesetTarget: Hashable {
    case builtin(id: String, ruleName: String?)
    case file(path: String, ruleName: String?)

    var ruleName: String? {
        switch self {
        case .builtin(_, let ruleName), .file(_, let ruleName):
            return ruleName
        }
    }

    var isBuiltin: Bool {
        if case .builtin = self {
            return true
        }
        return false
    }
}
