import Foundation

public enum ArgumentParser {
    public static func parse(_ arguments: [String]) throws -> ParsedCommand {
        guard !arguments.isEmpty else {
            throw CLIParseError.missingArguments
        }
        if let infoCommand = matchInfoCommand(arguments) {
            return infoCommand
        }
        let parsed = try FlagScanner.scan(arguments)
        let options = try buildOptions(positionals: parsed.positionals, state: parsed.state)
        return .run(options)
    }

    private static func matchInfoCommand(_ arguments: [String]) -> ParsedCommand? {
        for arg in arguments {
            if arg == "--version" {
                return .showVersion
            }
            if arg == "--help" || arg == "-h" {
                return .showHelp
            }
        }
        if arguments[0] == "help" {
            return .showHelp
        }
        return nil
    }

    private static func buildOptions(
        positionals: [String],
        state: RawFlagState
    ) throws -> CLIOptions {
        guard positionals.count >= 3 else {
            throw CLIParseError.missingArguments
        }
        guard positionals.count == 3 else {
            throw CLIParseError.invalidArgument("unexpected argument \"\(positionals[3])\"")
        }

        let paths = splitCSV(positionals[0])
        guard !paths.isEmpty else {
            throw CLIParseError.invalidArgument("no paths given")
        }
        let rulesets = splitCSV(positionals[2])
        guard !rulesets.isEmpty else {
            throw CLIParseError.invalidArgument("no rulesets given")
        }

        let format = try resolveFormat(positionals[1], color: state.color)
        let rulesetOptions = RulesetLoadOptions(
            minPriority: state.minPriority,
            maxPriority: state.maxPriority,
            enable: splitCSV(state.enable),
            disable: splitCSV(state.disable),
            verbose: state.verbose
        )
        let discovery = DiscoveryOptions(
            paths: paths,
            suffixes: normalizeSuffixes(splitCSV(state.suffixes)),
            excludeSubstrings: splitCSV(state.exclude),
            ignoreTests: state.ignoreTests
        )
        return CLIOptions(
            discovery: discovery,
            format: format,
            rulesets: positionals[2],
            reportFile: state.reportFile.isEmpty ? nil : state.reportFile,
            strict: state.strict,
            ignoreErrors: state.ignoreErrors,
            ignoreViolations: state.ignoreViolations,
            rulesetOptions: rulesetOptions
        )
    }

    private static func resolveFormat(_ raw: String, color: Bool) throws -> ReportFormat {
        let effective = (raw == "text" && color) ? "ansi" : raw
        guard let format = ReportFormat(rawValue: effective) else {
            let available = ReportFormat.allNames.joined(separator: ", ")
            throw CLIParseError.invalidArgument(
                "unknown report format \"\(effective)\". Available: \(available)"
            )
        }
        return format
    }

    private static func splitCSV(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func normalizeSuffixes(_ items: [String]) -> [String] {
        guard !items.isEmpty else {
            return [".swift"]
        }
        return items.map { $0.hasPrefix(".") ? $0 : ".\($0)" }
    }
}

private struct RawFlagState: Sendable {
    var reportFile = ""
    var suffixes = ""
    var exclude = ""
    var enable = ""
    var disable = ""
    var minPriority = 0
    var maxPriority = 0
    var ignoreTests = false
    var strict = false
    var color = false
    var verbose = false
    var ignoreErrors = false
    var ignoreViolations = false
}

private struct ScannedArguments {
    let positionals: [String]
    let state: RawFlagState
}

private enum FlagScanner {
    private static let boolHandlers: [String: @Sendable (inout RawFlagState) -> Void] = [
        "--ignore-tests": { $0.ignoreTests = true },
        "--strict": { $0.strict = true },
        "--color": { $0.color = true },
        "--verbose": { $0.verbose = true },
        "-v": { $0.verbose = true },
        "--ignore-errors-on-exit": { $0.ignoreErrors = true },
        "--ignore-violations-on-exit": { $0.ignoreViolations = true },
    ]

    private static let stringHandlers: [String: @Sendable (inout RawFlagState, String) -> Void] = [
        "--reportfile": { $0.reportFile = $1 },
        "--report-file": { $0.reportFile = $1 },
        "--suffixes": { $0.suffixes = $1 },
        "--exclude": { $0.exclude = $1 },
        "--enable": { $0.enable = $1 },
        "--only": { $0.enable = $1 },
        "--disable": { $0.disable = $1 },
    ]

    private static let priorityHandlers: [String: @Sendable (inout RawFlagState, Int) -> Void] = [
        "--minimumpriority": { $0.minPriority = $1 },
        "--minimum-priority": { $0.minPriority = $1 },
        "--maximumpriority": { $0.maxPriority = $1 },
        "--maximum-priority": { $0.maxPriority = $1 },
    ]

    static func scan(_ arguments: [String]) throws -> ScannedArguments {
        var state = RawFlagState()
        var positionals: [String] = []
        let limit = arguments.count
        var index = 0

        while index < limit {
            let token = arguments[index]
            index += 1
            let split = splitOptionToken(token)
            if let handler = boolHandlers[split.name] {
                try applyBoolFlag(name: split.name, inlineValue: split.value, handler: handler, state: &state)
            } else if let handler = stringHandlers[split.name] {
                let value = try takeValue(flag: split.name, inlineValue: split.value, arguments: arguments, index: &index, limit: limit)
                handler(&state, value)
            } else if let handler = priorityHandlers[split.name] {
                let raw = try takeValue(flag: split.name, inlineValue: split.value, arguments: arguments, index: &index, limit: limit)
                handler(&state, try parsePriority(raw, flag: split.name))
            } else if token.hasPrefix("--") {
                throw CLIParseError.invalidArgument("unknown option: \(token)")
            } else {
                positionals.append(token)
            }
        }
        return ScannedArguments(positionals: positionals, state: state)
    }

    private static func splitOptionToken(_ token: String) -> (name: String, value: String?) {
        guard token.hasPrefix("--"), let eqIndex = token.firstIndex(of: "=") else {
            return (token, nil)
        }
        let name = String(token[..<eqIndex])
        let value = String(token[token.index(after: eqIndex)...])
        return (name, value)
    }

    private static func applyBoolFlag(
        name: String,
        inlineValue: String?,
        handler: @Sendable (inout RawFlagState) -> Void,
        state: inout RawFlagState
    ) throws {
        guard inlineValue == nil else {
            throw CLIParseError.invalidArgument("option \(name) does not take a value")
        }
        handler(&state)
    }

    private static func takeValue(
        flag: String,
        inlineValue: String?,
        arguments: [String],
        index: inout Int,
        limit: Int
    ) throws -> String {
        if let inlineValue {
            guard !inlineValue.isEmpty else {
                throw CLIParseError.invalidArgument("\(flag) requires a value")
            }
            return inlineValue
        }
        guard index < limit, !arguments[index].hasPrefix("--") else {
            throw CLIParseError.invalidArgument("\(flag) requires a value")
        }
        let value = arguments[index]
        index += 1
        return value
    }

    private static func parsePriority(_ raw: String, flag: String) throws -> Int {
        guard let value = Int(raw), value >= 0 else {
            throw CLIParseError.invalidArgument("invalid value for \(flag): \"\(raw)\"")
        }
        return value
    }
}
