import Foundation

public struct DiscoveryOptions: Sendable, Equatable {
    public let paths: [String]
    public let suffixes: [String]
    public let excludeSubstrings: [String]
    public let excludePatterns: [String]
    public let ignoreTests: Bool

    public init(
        paths: [String],
        suffixes: [String] = [".swift"],
        excludeSubstrings: [String] = [],
        excludePatterns: [String] = [],
        ignoreTests: Bool = false
    ) {
        self.paths = paths
        self.suffixes = suffixes
        self.excludeSubstrings = excludeSubstrings
        self.excludePatterns = excludePatterns
        self.ignoreTests = ignoreTests
    }
}

public enum DiscoveryError: Error, CustomStringConvertible, Sendable, Equatable {
    case pathNotFound(String)
    case unreadableDirectory(String)

    public var description: String {
        switch self {
        case .pathNotFound(let path):
            return "Path not found: \(path)"
        case .unreadableDirectory(let path):
            return "Cannot read directory: \(path)"
        }
    }
}

public enum SourceFinder {
    private static let skippedDirectories: Set<String> = [
        ".git",
        ".build",
        ".swiftpm",
        "DerivedData",
        "node_modules",
        "vendor",
        "Pods",
        "Carthage",
        ".worktrees",
    ]

    public static func discover(options: DiscoveryOptions) throws -> [String] {
        let filter = DiscoveryFilter(options: options)
        var collector = DiscoveryCollector(filter: filter)
        for path in options.paths {
            try collector.visitExplicit(path)
        }
        return collector.sortedPaths()
    }

    static func shouldSkipDirectory(named name: String) -> Bool {
        skippedDirectories.contains(name)
    }

    static func canonicalPath(for path: String) -> String {
        URL(fileURLWithPath: path)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    static func joinPath(_ base: String, _ entry: String) -> String {
        if base == "." {
            return entry
        }
        if base.hasSuffix("/") {
            return "\(base)\(entry)"
        }
        return "\(base)/\(entry)"
    }
}

private struct DiscoveryCollector {
    private let filter: DiscoveryFilter
    private let fileManager = FileManager.default
    private var visitedDirs: Set<String> = []
    private var seenFiles: Set<String> = []
    private var results: [String] = []

    init(filter: DiscoveryFilter) {
        self.filter = filter
    }

    mutating func visitExplicit(_ path: String) throws {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw DiscoveryError.pathNotFound(path)
        }
        if isDirectory.boolValue {
            try walkDirectory(at: path)
        } else {
            addIfIncluded(path)
        }
    }

    func sortedPaths() -> [String] {
        results.sorted()
    }

    private mutating func walkDirectory(at dirPath: String) throws {
        let canonical = SourceFinder.canonicalPath(for: dirPath)
        guard visitedDirs.insert(canonical).inserted else {
            return
        }
        let entries: [String]
        do {
            entries = try fileManager.contentsOfDirectory(atPath: dirPath).sorted()
        } catch {
            throw DiscoveryError.unreadableDirectory(dirPath)
        }
        for entry in entries {
            try visitEntry(entry, in: dirPath)
        }
    }

    private mutating func visitEntry(_ entry: String, in dirPath: String) throws {
        let childPath = SourceFinder.joinPath(dirPath, entry)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: childPath, isDirectory: &isDirectory) else {
            return
        }
        if isDirectory.boolValue {
            if !SourceFinder.shouldSkipDirectory(named: entry) {
                try walkDirectory(at: childPath)
            }
            return
        }
        addIfIncluded(childPath)
    }

    private mutating func addIfIncluded(_ path: String) {
        guard filter.shouldInclude(path) else {
            return
        }
        let canonical = SourceFinder.canonicalPath(for: path)
        if seenFiles.insert(canonical).inserted {
            results.append(path)
        }
    }
}

private struct DiscoveryFilter {
    private let suffixes: [String]
    private let excludeSubstrings: [String]
    private let excludeRegexes: [NSRegularExpression]
    private let ignoreTests: Bool

    init(options: DiscoveryOptions) {
        self.suffixes = Self.normalizeSuffixes(options.suffixes)
        self.excludeSubstrings = options.excludeSubstrings
            .map(GlobMatcher.normalizePath)
            .filter { !$0.isEmpty }
        self.excludeRegexes = options.excludePatterns.compactMap(GlobMatcher.compile)
        self.ignoreTests = options.ignoreTests
    }

    func shouldInclude(_ path: String) -> Bool {
        let cleaned = GlobMatcher.normalizePath(path)
        guard hasMatchingSuffix(cleaned) else {
            return false
        }
        if ignoreTests && isTestPath(cleaned) {
            return false
        }
        if isExcludedBySubstring(cleaned) {
            return false
        }
        return !excludeRegexes.contains { GlobMatcher.matches($0, path: cleaned) }
    }

    private func hasMatchingSuffix(_ path: String) -> Bool {
        suffixes.contains { path.hasSuffix($0) }
    }

    private func isExcludedBySubstring(_ cleanedPath: String) -> Bool {
        excludeSubstrings.contains { cleanedPath.contains($0) }
    }

    private func isTestPath(_ cleanedPath: String) -> Bool {
        let components = cleanedPath.split(separator: "/")
        if components.contains("Tests") {
            return true
        }
        guard let basename = components.last else {
            return false
        }
        return basename.hasSuffix("Tests.swift") || basename.hasSuffix("Test.swift")
    }

    private static func normalizeSuffixes(_ raw: [String]) -> [String] {
        let normalized = raw.compactMap { item -> String? in
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return trimmed.hasPrefix(".") ? trimmed : ".\(trimmed)"
        }
        return normalized.isEmpty ? [".swift"] : normalized
    }
}
