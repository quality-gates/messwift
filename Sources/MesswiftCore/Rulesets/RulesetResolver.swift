import Foundation

struct RulesetResolver {
    private static let builtinNames: Set<String> = Set(RuleCatalog.builtinRulesetNames)

    private static let builtinOwnerByRule: [String: String] = {
        var owners: [String: String] = [:]
        for preset in ["codesize", "design", "unusedcode"] {
            for rule in RuleCatalog.defaultRules(for: preset) {
                owners[rule.descriptor.name] = preset
            }
        }
        return owners
    }()

    private var cache: [String: ParsedRuleset] = [:]

    mutating func loadSource(for target: RulesetTarget) throws -> (ruleset: ParsedRuleset, key: String) {
        let key = Self.canonicalKey(for: target)
        if let cached = cache[key] {
            return (cached, key)
        }
        let parsed: ParsedRuleset
        switch target {
        case .builtin(let id, _):
            parsed = RulesetXMLDecoder.builtinRuleset(named: id)
        case .file(let path, _):
            parsed = try Self.readXMLRuleset(at: path)
        }
        cache[key] = parsed
        return (parsed, key)
    }

    static func resolveTarget(_ reference: String, fromDir: String) throws -> RulesetTarget {
        if let direct = resolveWholeRuleset(reference, fromDir: fromDir) {
            return direct
        }
        if let split = splitSingleRuleReference(reference, fromDir: fromDir) {
            return split
        }
        if let owner = builtinOwnerByRule[reference] {
            return .builtin(id: owner, ruleName: reference)
        }
        throw RulesetError.unknownRuleset(reference)
    }

    static func canonicalKey(for target: RulesetTarget) -> String {
        switch target {
        case .builtin(let id, _):
            return "builtin:\(id)"
        case .file(let path, _):
            return URL(fileURLWithPath: path)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
        }
    }

    static func sourceDirectory(for key: String) -> String {
        if key.hasPrefix("builtin:") {
            return ""
        }
        return URL(fileURLWithPath: key).deletingLastPathComponent().path
    }

    private static func readXMLRuleset(at path: String) throws -> ParsedRuleset {
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw RulesetError.unknownRuleset(path)
        }
        let root: XMLElementNode
        do {
            root = try XMLTreeParser.parse(data: data)
        } catch {
            throw RulesetError.malformedXML(source: path, detail: "\(error)")
        }
        return try RulesetXMLDecoder.decode(node: root, source: path)
    }

    private static func resolveWholeRuleset(_ identifier: String, fromDir: String) -> RulesetTarget? {
        if let builtinID = matchBuiltinID(identifier, fromDir: fromDir) {
            return .builtin(id: builtinID, ruleName: nil)
        }
        let resolvedPath = resolvePath(identifier, fromDir: fromDir)
        if isExistingFile(at: resolvedPath) {
            return .file(path: resolvedPath, ruleName: nil)
        }
        return nil
    }

    private static func splitSingleRuleReference(_ reference: String, fromDir: String) -> RulesetTarget? {
        guard let slash = reference.lastIndex(of: "/") else { return nil }
        let left = String(reference[..<slash])
        let right = String(reference[reference.index(after: slash)...])
        guard !left.isEmpty, !right.isEmpty else { return nil }

        if let builtinID = matchBuiltinID(left, fromDir: fromDir) {
            return .builtin(id: builtinID, ruleName: right)
        }
        let resolvedPath = resolvePath(left, fromDir: fromDir)
        if isExistingFile(at: resolvedPath) {
            return .file(path: resolvedPath, ruleName: right)
        }
        return nil
    }

    private static func matchBuiltinID(_ identifier: String, fromDir: String) -> String? {
        if builtinNames.contains(identifier) {
            return identifier
        }
        guard identifier.hasPrefix("rulesets/"), identifier.hasSuffix(".xml") else {
            return nil
        }
        let trimmed = String(identifier.dropFirst("rulesets/".count).dropLast(".xml".count))
        guard builtinNames.contains(trimmed) else {
            return nil
        }
        let diskPath = resolvePath(identifier, fromDir: fromDir)
        if isExistingFile(at: diskPath) {
            return nil
        }
        return trimmed
    }

    private static func resolvePath(_ part: String, fromDir: String) -> String {
        if fromDir.isEmpty || part.hasPrefix("/") {
            return part
        }
        return URL(fileURLWithPath: fromDir).appendingPathComponent(part).path
    }

    private static func isExistingFile(at path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return exists && !isDirectory.boolValue
    }
}
