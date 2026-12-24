import Foundation

public enum CommandLineTool {
    public static func execute(arguments: [String]) -> CLIResult {
        do {
            switch try ArgumentParser.parse(arguments) {
            case .showVersion:
                return CLIResult(
                    exitCode: CLIExitCode.success,
                    stdout: Data("messwift \(MesswiftVersion.current)\n".utf8)
                )
            case .showHelp:
                return CLIResult(
                    exitCode: CLIExitCode.success,
                    stdout: Data(CLIUsage.text().utf8)
                )
            case .run(let options):
                return CLIRunner.run(options)
            }
        } catch CLIParseError.missingArguments {
            return CLIResult(
                exitCode: CLIExitCode.error,
                stderr: Data(CLIUsage.text().utf8)
            )
        } catch {
            return CLIResult(
                exitCode: CLIExitCode.error,
                stderr: Data("error: \(error)\n".utf8)
            )
        }
    }

    public static func run(arguments: [String]) -> Int32 {
        let result = execute(arguments: arguments)
        if !result.stdout.isEmpty {
            FileHandle.standardOutput.write(result.stdout)
        }
        if !result.stderr.isEmpty {
            FileHandle.standardError.write(result.stderr)
        }
        return result.exitCode
    }
}

private enum CLIRunner {
    static func run(_ options: CLIOptions) -> CLIResult {
        var stderrLines = ""
        do {
            let loaded = try RulesetLoader.load(
                spec: options.rulesets,
                options: options.rulesetOptions
            )
            for warning in loaded.warnings {
                stderrLines += "warning: \(warning)\n"
            }

            let files = try SourceFinder.discover(
                options: DiscoveryOptions(
                    paths: options.discovery.paths,
                    suffixes: options.discovery.suffixes,
                    excludeSubstrings: options.discovery.excludeSubstrings,
                    excludePatterns: loaded.excludePatterns,
                    ignoreTests: options.discovery.ignoreTests
                )
            )
            let report = Analyzer.analyzeFiles(paths: files, rules: loaded.rules)
            let rendered = try ReportRenderer.render(report, format: options.format)
            let stdout = try deliverReport(rendered, reportFile: options.reportFile)
            let code = exitCode(
                hasErrors: !report.errors.isEmpty,
                hasViolations: !report.violations.isEmpty,
                ignoreErrors: options.ignoreErrors,
                ignoreViolations: options.ignoreViolations
            )
            return CLIResult(exitCode: code, stdout: stdout, stderr: Data(stderrLines.utf8))
        } catch {
            stderrLines += "error: \(error)\n"
            return CLIResult(exitCode: CLIExitCode.error, stderr: Data(stderrLines.utf8))
        }
    }

    private static func deliverReport(_ data: Data, reportFile: String?) throws -> Data {
        guard let reportFile else {
            return data
        }
        try ReportFileWriter.write(data, to: reportFile)
        return Data()
    }

    private static func exitCode(
        hasErrors: Bool,
        hasViolations: Bool,
        ignoreErrors: Bool,
        ignoreViolations: Bool
    ) -> Int32 {
        if hasErrors && !ignoreErrors {
            return CLIExitCode.processingError
        }
        if hasViolations && !ignoreViolations {
            return CLIExitCode.violation
        }
        return CLIExitCode.success
    }
}

private enum ReportFileWriter {
    static func write(_ data: Data, to path: String) throws {
        let fileURL = URL(fileURLWithPath: path)
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL)
    }
}

private enum CLIUsage {
    static func text() -> String {
        let formats = ReportFormat.allNames.joined(separator: ", ")
        let rulesets = RuleCatalog.builtinRulesetNames.joined(separator: ", ")
        return """
        messwift \(MesswiftVersion.current) - a PHPMD-style mess detector for Swift

        Usage:
          messwift <paths> <format> <ruleset[,...]> [options]

        Arguments:
          paths      Comma-separated files or directories to scan.
          format     Report format: \(formats)
          ruleset    Comma-separated built-in rulesets or ruleset XML files.
                     Built-in: \(rulesets)

        Options:
          --minimumpriority <n>          Only rules with priority <= n.
          --maximumpriority <n>          Only rules with priority >= n.
          --reportfile <file>            Write the report to a file.
          --suffixes <list>              File extensions to scan (default: swift).
          --exclude <list>               Path substrings to exclude (./ prefixes cleaned).
          --enable, --only <list>        Run only these rules (comma-separated names).
          --disable <list>               Skip these rules (comma-separated names).
          --ignore-tests                 Skip *Tests.swift, *Test.swift, and Tests/ paths.
          --strict                       Also report suppressed violations.
          --color                        Colorize text output.
          --verbose, -v                  Verbose diagnostics.
          --ignore-errors-on-exit        Exit 0 even if parse errors occurred.
          --ignore-violations-on-exit    Exit 0 even if violations were found.
          --version                      Print version.
          --help, -h                     Show this help.

        Exit codes: 0 = clean, 1 = error, 2 = violations found, 3 = processing error.

        """
    }
}
