import Foundation

enum RulesetXMLDecoder {
    static func decode(node: XMLElementNode, source: String) throws -> ParsedRuleset {
        guard node.name == "ruleset" else {
            throw RulesetError.invalidRootElement(source: source, actual: node.name)
        }
        let name = node.attributes["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let excludePatterns = parseExcludePatterns(in: node)
        var rules: [ParsedRule] = []
        for child in node.children where child.name == "rule" {
            if let parsed = try parseRule(child) {
                rules.append(parsed)
            }
        }
        return ParsedRuleset(name: name, excludePatterns: excludePatterns, rules: rules)
    }

    static func builtinRuleset(named id: String) -> ParsedRuleset {
        let configured = RuleCatalog.defaultRules(for: id)
        let definitions: [ParsedRule] = configured.map { rule in
            let descriptor = rule.descriptor
            let props = rule.properties.values
                .sorted { $0.key < $1.key }
                .map { ParsedProperty(name: $0.key, value: $0.value) }
            let doc = RuleDocumentation(
                messageTemplate: descriptor.messageTemplate,
                externalInfoURL: descriptor.externalInfoURL,
                description: descriptor.description,
                since: descriptor.since
            )
            let def = ParsedRuleDef(
                name: descriptor.name,
                phpmdClass: descriptor.phpmdClass,
                ruleSetName: rule.ruleSetName,
                documentation: doc,
                priority: rule.priority,
                properties: props
            )
            return .definition(def)
        }
        let setName = configured.first?.ruleSetName ?? id
        return ParsedRuleset(name: setName, excludePatterns: [], rules: definitions)
    }

    private static func parseExcludePatterns(in root: XMLElementNode) -> [String] {
        root.children
            .filter { $0.name == "exclude-pattern" }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseRule(_ node: XMLElementNode) throws -> ParsedRule? {
        let ref = node.attributes["ref"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !ref.isEmpty {
            return .reference(try parseRuleRef(node, ref: ref))
        }
        let phpmdClass = node.attributes["class"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !phpmdClass.isEmpty {
            return .definition(try parseRuleDef(node, phpmdClass: phpmdClass))
        }
        return nil
    }

    private static func parseRuleRef(_ node: XMLElementNode, ref: String) throws -> ParsedRuleRef {
        let priority = try parsePriority(in: node, ruleLabel: ref)
        let properties = parseProperties(in: node)
        let excludes = parseExcludes(in: node)
        return ParsedRuleRef(
            ref: ref,
            excludes: excludes,
            overrideSpec: ParsedRuleOverride(priority: priority, properties: properties)
        )
    }

    private static func parseRuleDef(_ node: XMLElementNode, phpmdClass: String) throws -> ParsedRuleDef {
        let name = node.attributes["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = name.isEmpty ? phpmdClass : name
        let priority = try parsePriority(in: node, ruleLabel: label)
        let properties = parseProperties(in: node)
        let descriptionText = node.children
            .first(where: { $0.name == "description" })?
            .text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let documentation = RuleDocumentation(
            messageTemplate: node.attributes["message"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            externalInfoURL: node.attributes["externalInfoUrl"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            description: descriptionText,
            since: node.attributes["since"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
        return ParsedRuleDef(
            name: name,
            phpmdClass: phpmdClass,
            ruleSetName: nil,
            documentation: documentation,
            priority: priority,
            properties: properties
        )
    }

    private static func parsePriority(in node: XMLElementNode, ruleLabel: String) throws -> Int? {
        guard let priorityNode = node.children.first(where: { $0.name == "priority" }) else {
            return nil
        }
        let raw = priorityNode.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(raw), (1...5).contains(value) else {
            throw RulesetError.invalidPriority(rule: ruleLabel, value: raw)
        }
        return value
    }

    private static func parseExcludes(in node: XMLElementNode) -> Set<String> {
        var result: Set<String> = []
        for child in node.children where child.name == "exclude" {
            if let excluded = child.attributes["name"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !excluded.isEmpty {
                result.insert(excluded)
            }
        }
        return result
    }

    private static func parseProperties(in node: XMLElementNode) -> [ParsedProperty] {
        var result: [ParsedProperty] = []
        for propsContainer in node.children where propsContainer.name == "properties" {
            for propNode in propsContainer.children where propNode.name == "property" {
                if let property = parseProperty(propNode) {
                    result.append(property)
                }
            }
        }
        return result
    }

    private static func parseProperty(_ node: XMLElementNode) -> ParsedProperty? {
        guard let name = node.attributes["name"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return nil
        }
        if let attrValue = node.attributes["value"] {
            return ParsedProperty(name: name, value: attrValue)
        }
        if let valueChild = node.children.first(where: { $0.name == "value" }) {
            let trimmed = valueChild.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedProperty(name: name, value: trimmed)
        }
        return nil
    }
}
