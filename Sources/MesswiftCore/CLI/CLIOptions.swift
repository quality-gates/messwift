import Foundation

public enum CLIExitCode {
    public static let success: Int32 = 0
    public static let error: Int32 = 1
    public static let violation: Int32 = 2
    public static let processingError: Int32 = 3
}

public struct CLIResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data = Data(), stderr: Data = Data()) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct CLIOptions: Sendable, Equatable {
    public var discovery: DiscoveryOptions
    public var format: ReportFormat
    public var rulesets: String
    public var reportFile: String?
    public var strict: Bool
    public var ignoreErrors: Bool
    public var ignoreViolations: Bool
    public var rulesetOptions: RulesetLoadOptions

    public init(
        discovery: DiscoveryOptions,
        format: ReportFormat,
        rulesets: String,
        reportFile: String? = nil,
        strict: Bool = false,
        ignoreErrors: Bool = false,
        ignoreViolations: Bool = false,
        rulesetOptions: RulesetLoadOptions = RulesetLoadOptions()
    ) {
        self.discovery = discovery
        self.format = format
        self.rulesets = rulesets
        self.reportFile = reportFile
        self.strict = strict
        self.ignoreErrors = ignoreErrors
        self.ignoreViolations = ignoreViolations
        self.rulesetOptions = rulesetOptions
    }
}

public enum ParsedCommand: Sendable, Equatable {
    case showVersion
    case showHelp
    case run(CLIOptions)
}

public enum CLIParseError: Error, CustomStringConvertible, Sendable, Equatable {
    case missingArguments
    case invalidArgument(String)

    public var description: String {
        switch self {
        case .missingArguments:
            return "missing required arguments"
        case .invalidArgument(let message):
            return message
        }
    }
}
