import Foundation

public enum ThresholdBoundary: Sendable, Hashable {
    case atOrAbove
    case above

    public func isViolated(value: Int, threshold: Int) -> Bool {
        switch self {
        case .atOrAbove:
            return value >= threshold
        case .above:
            return value > threshold
        }
    }
}

public enum PHPMDRegex {
    private static let allowedFlags: Set<Character> = ["i", "m", "s", "x", "u"]

    public static func compile(_ pattern: String) -> NSRegularExpression? {
        guard !pattern.isEmpty else { return nil }
        if let parsed = unwrapDelimited(pattern) {
            if let regex = try? NSRegularExpression(pattern: parsed.body, options: options(from: parsed.flags)) {
                return regex
            }
        }
        return try? NSRegularExpression(pattern: pattern, options: [])
    }

    public static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func unwrapDelimited(_ pattern: String) -> (body: String, flags: String)? {
        if pattern.hasPrefix("(") {
            return extractDelimited(pattern, closing: ")")
        }
        if pattern.hasPrefix("/") {
            return extractDelimited(pattern, closing: "/")
        }
        return nil
    }

    private static func extractDelimited(
        _ pattern: String,
        closing: Character
    ) -> (body: String, flags: String)? {
        guard let closeIndex = pattern.lastIndex(of: closing), closeIndex > pattern.startIndex else {
            return nil
        }
        let flagsStart = pattern.index(after: closeIndex)
        let flags = String(pattern[flagsStart...])
        guard flags.allSatisfy({ allowedFlags.contains($0) }) else {
            return nil
        }
        let bodyStart = pattern.index(after: pattern.startIndex)
        let body = String(pattern[bodyStart..<closeIndex])
        return (body, flags)
    }

    private static func options(from flags: String) -> NSRegularExpression.Options {
        var result: NSRegularExpression.Options = []
        for flag in flags {
            result.formUnion(option(for: flag))
        }
        return result
    }

    private static func option(for flag: Character) -> NSRegularExpression.Options {
        switch flag {
        case "i":
            return .caseInsensitive
        case "m":
            return .anchorsMatchLines
        case "s":
            return .dotMatchesLineSeparators
        case "x":
            return .allowCommentsAndWhitespace
        default:
            return []
        }
    }
}

public struct RuleProperties: Sendable, Hashable {
    private static let truthyValues: Set<String> = ["true", "1", "yes", "on"]
    private static let falsyValues: Set<String> = ["false", "0", "no", "off"]

    public let values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public func int(_ key: String, default defaultValue: Int) -> Int {
        guard let raw = values[key], let parsed = Int(raw) else {
            return defaultValue
        }
        return parsed
    }

    public func bool(_ key: String, default defaultValue: Bool) -> Bool {
        guard let raw = values[key]?.lowercased() else {
            return defaultValue
        }
        if Self.truthyValues.contains(raw) {
            return true
        }
        if Self.falsyValues.contains(raw) {
            return false
        }
        return defaultValue
    }

    public func string(_ key: String, default defaultValue: String) -> String {
        values[key] ?? defaultValue
    }

    public func merging(_ overrides: RuleProperties) -> RuleProperties {
        var merged = values
        for (key, value) in overrides.values {
            merged[key] = value
        }
        return RuleProperties(merged)
    }
}

public struct RuleDocumentation: Sendable, Hashable {
    public let messageTemplate: String
    public let externalInfoURL: String
    public let description: String
    public let since: String

    public init(
        messageTemplate: String,
        externalInfoURL: String,
        description: String,
        since: String
    ) {
        self.messageTemplate = messageTemplate
        self.externalInfoURL = externalInfoURL
        self.description = description
        self.since = since
    }
}

public struct RuleDescriptor: Sendable, Hashable {
    public let name: String
    public let phpmdClass: String
    public let defaultRuleSet: String
    public let priority: Int
    public let messageTemplate: String
    public let externalInfoURL: String
    public let description: String
    public let since: String
    public let defaultProperties: RuleProperties
    public let knownProperties: Set<String>

    public init(
        name: String,
        phpmdClass: String,
        defaultRuleSet: String,
        priority: Int,
        documentation: RuleDocumentation,
        defaultProperties: RuleProperties = RuleProperties(),
        knownProperties: Set<String> = []
    ) {
        self.name = name
        self.phpmdClass = phpmdClass
        self.defaultRuleSet = defaultRuleSet
        self.priority = priority
        self.messageTemplate = documentation.messageTemplate
        self.externalInfoURL = documentation.externalInfoURL
        self.description = documentation.description
        self.since = documentation.since
        self.defaultProperties = defaultProperties
        self.knownProperties = knownProperties
    }
}

public enum RuleEvaluator: Sendable {
    case function(@Sendable (FunctionFacts, RuleContext) -> [Violation])
    case type(@Sendable (TypeFacts, RuleContext) -> [Violation])
    case project(@Sendable (ProjectFacts, RuleContext) -> [Violation])
    case none
}

public struct RuleContext: Sendable {
    public let descriptor: RuleDescriptor
    public let ruleSetName: String
    public let priority: Int
    public let properties: RuleProperties

    public init(
        descriptor: RuleDescriptor,
        ruleSetName: String,
        priority: Int,
        properties: RuleProperties
    ) {
        self.descriptor = descriptor
        self.ruleSetName = ruleSetName
        self.priority = priority
        self.properties = properties
    }

    public func makeFunctionViolation(
        for function: FunctionFacts,
        span: SourceSpan? = nil,
        args: [String]
    ) -> Violation {
        let effectiveSpan = span ?? function.span
        let isMethod = function.ownerType != nil
        let location = ViolationLocation(
            file: effectiveSpan.file,
            beginLine: effectiveSpan.beginLine,
            endLine: effectiveSpan.endLine,
            packageName: function.ownerKey?.module ?? SourceParser.inferModule(from: effectiveSpan.file)
        )
        let symbol = ViolationSymbol(
            typeName: function.ownerType ?? "",
            methodName: isMethod ? function.name : "",
            functionName: isMethod ? "" : function.name
        )
        return buildViolation(location: location, symbol: symbol, args: args)
    }

    public func makeTypeViolation(
        for type: TypeFacts,
        span: SourceSpan? = nil,
        args: [String]
    ) -> Violation {
        let effectiveSpan = span ?? type.primarySpan
        let location = ViolationLocation(
            file: effectiveSpan.file,
            beginLine: effectiveSpan.beginLine,
            endLine: effectiveSpan.endLine,
            packageName: type.key.module
        )
        let symbol = ViolationSymbol(typeName: type.name)
        return buildViolation(location: location, symbol: symbol, args: args)
    }

    public func makeFileViolation(
        file: String,
        packageName: String,
        beginLine: Int,
        endLine: Int,
        args: [String]
    ) -> Violation {
        let location = ViolationLocation(
            file: file,
            beginLine: beginLine,
            endLine: endLine,
            packageName: packageName
        )
        return buildViolation(location: location, symbol: .empty, args: args)
    }

    private func buildViolation(
        location: ViolationLocation,
        symbol: ViolationSymbol,
        args: [String]
    ) -> Violation {
        Violation(
            rule: descriptor.name,
            ruleSet: ruleSetName,
            priority: priority,
            description: MessageFormatter.format(descriptor.messageTemplate, args: args),
            externalInfoURL: descriptor.externalInfoURL,
            location: location,
            symbol: symbol
        )
    }
}

public enum MessageFormatter {
    public static func format(_ template: String, args: [String]) -> String {
        var result = ""
        var index = template.startIndex

        while index < template.endIndex {
            if template[index] == "{",
               let match = parsePlaceholder(in: template, from: index),
               match.argIndex < args.count {
                result.append(args[match.argIndex])
                index = match.nextIndex
                continue
            }
            result.append(template[index])
            index = template.index(after: index)
        }
        return result
    }

    private static func parsePlaceholder(
        in template: String,
        from openBrace: String.Index
    ) -> (argIndex: Int, nextIndex: String.Index)? {
        var cursor = template.index(after: openBrace)
        let digitsStart = cursor
        while cursor < template.endIndex, template[cursor].isASCII, template[cursor].isNumber {
            cursor = template.index(after: cursor)
        }
        guard cursor > digitsStart,
              cursor < template.endIndex,
              template[cursor] == "}",
              let argIndex = Int(template[digitsStart..<cursor]) else {
            return nil
        }
        return (argIndex, template.index(after: cursor))
    }
}

public struct ConfiguredRule: Sendable {
    public let descriptor: RuleDescriptor
    public let ruleSetName: String
    public let priority: Int
    public let properties: RuleProperties
    public let evaluator: RuleEvaluator

    public var context: RuleContext {
        RuleContext(
            descriptor: descriptor,
            ruleSetName: ruleSetName,
            priority: priority,
            properties: properties
        )
    }

    public init(
        descriptor: RuleDescriptor,
        ruleSetName: String,
        priority: Int,
        properties: RuleProperties,
        evaluator: RuleEvaluator
    ) {
        self.descriptor = descriptor
        self.ruleSetName = ruleSetName
        self.priority = priority
        self.properties = properties
        self.evaluator = evaluator
    }

    public func withProperties(_ overrides: RuleProperties) -> ConfiguredRule {
        ConfiguredRule(
            descriptor: descriptor,
            ruleSetName: ruleSetName,
            priority: priority,
            properties: properties.merging(overrides),
            evaluator: evaluator
        )
    }
}
