import Foundation
import MesswiftCore
import Testing

private struct TemporaryWorkspace {
    let rootURL: URL

    init() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("messwift-cli-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.rootURL = dir
    }

    func path(_ relativePath: String) -> String {
        rootURL.appendingPathComponent(relativePath).path
    }

    @discardableResult
    func writeFile(_ relativePath: String, content: String) throws -> String {
        let url = rootURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(content.utf8).write(to: url)
        return url.path
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private struct ProcessOutput {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

private func packageRootURL() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func locateMesswiftBinary() throws -> URL {
    let fileManager = FileManager.default
    var candidates: [URL] = []

    if let firstArg = CommandLine.arguments.first, !firstArg.isEmpty {
        let executableDir = URL(fileURLWithPath: firstArg).deletingLastPathComponent()
        candidates.append(executableDir.appendingPathComponent("messwift"))
        candidates.append(executableDir.deletingLastPathComponent().appendingPathComponent("messwift"))
    }
    let root = packageRootURL()
    candidates.append(root.appendingPathComponent(".build/debug/messwift"))
    candidates.append(root.appendingPathComponent(".build/release/messwift"))

    for candidate in candidates where fileManager.isExecutableFile(atPath: candidate.path) {
        return candidate
    }
    throw DiscoveryError.pathNotFound("messwift executable not found; run swift build first")
}

private func runRealBinary(
    arguments: [String],
    currentDirectory: URL? = nil
) throws -> ProcessOutput {
    let binaryURL = try locateMesswiftBinary()
    let process = Process()
    process.executableURL = binaryURL
    process.arguments = arguments
    if let currentDirectory {
        process.currentDirectoryURL = currentDirectory
    }

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    try process.run()

    final class DataBox: @unchecked Sendable {
        var data = Data()
    }
    let stdoutBox = DataBox()
    let stderrBox = DataBox()
    let group = DispatchGroup()

    group.enter()
    DispatchQueue.global().async {
        stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }
    group.enter()
    DispatchQueue.global().async {
        stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }

    process.waitUntilExit()
    group.wait()

    return ProcessOutput(
        exitCode: process.terminationStatus,
        stdout: String(decoding: stdoutBox.data, as: UTF8.self),
        stderr: String(decoding: stderrBox.data, as: UTF8.self)
    )
}

private func utf8String(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self)
}

@Test func sourceFinderDiscoversRecursivelySkipsDefaultDirsAndDeduplicatesSorted() throws {
    let workspace = try TemporaryWorkspace()
    defer { workspace.cleanup() }

    let fileB = try workspace.writeFile("App/Sub/B.swift", content: "let b = 2\n")
    let fileA = try workspace.writeFile("App/A.swift", content: "let a = 1\n")
    try workspace.writeFile("App/Notes.txt", content: "ignore me\n")

    let skippedDirs = [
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
    for dir in skippedDirs {
        try workspace.writeFile("\(dir)/Skipped.swift", content: "let x = 0\n")
    }

    let discovered = try SourceFinder.discover(
        options: DiscoveryOptions(paths: [workspace.rootURL.path, fileA, fileB])
    )
    #expect(discovered == [fileA, fileB])
}

@Test func sourceFinderHonorsSuffixesExcludesIgnoreTestsAndGlobPatterns() throws {
    let workspace = try TemporaryWorkspace()
    defer { workspace.cleanup() }

    let kept = try workspace.writeFile("Sources/App/Core.swift", content: "let a = 1\n")
    let keptMetal = try workspace.writeFile("Sources/App/Shader.metal", content: "// shader\n")
    let helper = try workspace.writeFile("Sources/App/TestingHelper.swift", content: "let h = 1\n")
    try workspace.writeFile("Sources/App/CoreTests.swift", content: "let t = 1\n")
    try workspace.writeFile("Sources/App/CoreTest.swift", content: "let t = 2\n")
    try workspace.writeFile("Tests/AppTests/Fixture.swift", content: "let f = 1\n")
    try workspace.writeFile("Sources/Legacy/Old.swift", content: "let old = 1\n")
    try workspace.writeFile("Sources/Generated/Models.swift", content: "let gen = 1\n")
    try workspace.writeFile("Sources/Nested/Generated/Deep.swift", content: "let deep = 1\n")
    try workspace.writeFile("Sources/App/Temp1.swift", content: "let one = 1\n")

    let withSuffixes = try SourceFinder.discover(
        options: DiscoveryOptions(
            paths: [workspace.rootURL.path],
            suffixes: ["swift", ".metal"],
            excludeSubstrings: ["./Sources/Legacy"],
            excludePatterns: ["**/Generated/*.swift", "Sources/App/Temp?.swift"],
            ignoreTests: true
        )
    )
    #expect(withSuffixes == [kept, keptMetal, helper].sorted())

    let relativeExclude = try SourceFinder.discover(
        options: DiscoveryOptions(
            paths: [workspace.path("Sources/Legacy/Old.swift")],
            excludeSubstrings: ["./Legacy/Old.swift"]
        )
    )
    #expect(relativeExclude.isEmpty)

    let globAllNested = try SourceFinder.discover(
        options: DiscoveryOptions(
            paths: [workspace.rootURL.path],
            excludePatterns: ["**/Generated/**", "**/Tests/**", "**/*Test*.swift", "**/Legacy/**"]
        )
    )
    #expect(globAllNested.contains(kept))
    #expect(!globAllNested.contains(where: { $0.contains("Generated") || $0.contains("Legacy") }))
}

@Test func sourceFinderThrowsOnNonexistentPath() {
    let missing = "/nonexistent/messwift/path-\(UUID().uuidString).swift"
    #expect(throws: DiscoveryError.pathNotFound(missing)) {
        _ = try SourceFinder.discover(options: DiscoveryOptions(paths: [missing]))
    }
}

@Test func cliHandlesInfoFlagsAndValidationErrors() throws {
    let version = CommandLineTool.execute(arguments: ["--version"])
    #expect(version.exitCode == CLIExitCode.success)
    #expect(utf8String(version.stdout) == "messwift \(MesswiftVersion.current)\n")
    #expect(version.stderr.isEmpty)

    for helpArgs in [["--help"], ["-h"], ["help"], ["invalid", "--help", "--bogus"]] {
        let help = CommandLineTool.execute(arguments: helpArgs)
        #expect(help.exitCode == CLIExitCode.success)
        let text = utf8String(help.stdout)
        for format in ReportFormat.allNames {
            #expect(text.contains(format))
        }
        for ruleset in RuleCatalog.builtinRulesetNames {
            #expect(text.contains(ruleset))
        }
        #expect(text.contains("Reserved for future source suppressions."))
        #expect(text.contains("Do not exit 3 on parse errors."))
        #expect(text.contains("Do not exit 2 on violations."))
        #expect(help.stderr.isEmpty)
    }

    let noArgs = CommandLineTool.execute(arguments: [])
    #expect(noArgs.exitCode == CLIExitCode.error)
    #expect(utf8String(noArgs.stderr).contains("Usage:"))

    let tooFew = CommandLineTool.execute(arguments: ["Sources", "text"])
    #expect(tooFew.exitCode == CLIExitCode.error)
    #expect(utf8String(tooFew.stderr).contains("Usage:"))

    let invalidCases: [[String]] = [
        ["Sources", "text", "codesize", "extra"],
        ["Sources", "text", "codesize", "--unknown-flag"],
        ["Sources", "bogusformat", "codesize"],
        ["Sources", "text", "nonexistent_ruleset"],
        ["Sources", "text", "codesize", "--reportfile"],
        ["Sources", "text", "codesize", "--exclude", "--verbose"],
        ["Sources", "text", "codesize", "--minimumpriority", "abc"],
        ["Sources", "text", "codesize", "--maximum-priority=-2"],
        ["", "text", "codesize"],
        ["Sources", "text", ","],
        ["Sources", "text", "codesize", "--verbose=true"],
    ]
    for args in invalidCases {
        let result = CommandLineTool.execute(arguments: args)
        #expect(result.exitCode == CLIExitCode.error, "Expected exit 1 for \(args)")
        #expect(utf8String(result.stderr).hasPrefix("error: "), "Expected error prefix for \(args)")
    }
}

@Test func cliExitCodePrecedenceAndIgnoreExitFlags() throws {
    let workspace = try TemporaryWorkspace()
    defer { workspace.cleanup() }

    let clean = try workspace.writeFile(
        "Clean.swift",
        content: """
        struct Greeter {
            func greet(name: String) -> String {
                return "Hello, \\(name)"
            }
        }
        """
    )
    let violating = try workspace.writeFile(
        "Violating.swift",
        content: """
        func debugged() {
            print("debug")
        }
        """
    )
    let malformed = try workspace.writeFile(
        "Malformed.swift",
        content: """
        func broken( {
            let x =
        """
    )

    let cleanResult = CommandLineTool.execute(arguments: [clean, "text", "design,unusedcode,codesize"])
    #expect(cleanResult.exitCode == CLIExitCode.success)
    #expect(cleanResult.stdout.isEmpty)

    let violationResult = CommandLineTool.execute(arguments: [violating, "text", "design"])
    #expect(violationResult.exitCode == CLIExitCode.violation)
    #expect(utf8String(violationResult.stdout).contains("print"))

    let ignoredViolation = CommandLineTool.execute(
        arguments: [violating, "text", "design", "--ignore-violations-on-exit"]
    )
    #expect(ignoredViolation.exitCode == CLIExitCode.success)
    #expect(utf8String(ignoredViolation.stdout).contains("print"))

    let malformedResult = CommandLineTool.execute(arguments: [malformed, "text", "design"])
    #expect(malformedResult.exitCode == CLIExitCode.processingError)

    let ignoredMalformed = CommandLineTool.execute(
        arguments: [malformed, "text", "design", "--ignore-errors-on-exit"]
    )
    #expect(ignoredMalformed.exitCode == CLIExitCode.success)

    let combined = CommandLineTool.execute(
        arguments: ["\(violating),\(malformed)", "text", "design"]
    )
    #expect(combined.exitCode == CLIExitCode.processingError)

    let combinedIgnoreErrors = CommandLineTool.execute(
        arguments: ["\(violating),\(malformed)", "text", "design", "--ignore-errors-on-exit"]
    )
    #expect(combinedIgnoreErrors.exitCode == CLIExitCode.violation)
}

@Test func cliReportFileColorFiltersPrioritiesEqualsSyntaxAndCustomXML() throws {
    let workspace = try TemporaryWorkspace()
    defer { workspace.cleanup() }

    let kept = try workspace.writeFile(
        "Sources/Sample.swift",
        content: """
        func sample(unusedParam: Int) {
            let deadLocal = 42
            print("hello")
        }
        """
    )
    try workspace.writeFile(
        "Sources/Generated/Ignored.swift",
        content: """
        func ignoredDebug() {
            print("ignored")
        }
        """
    )
    let rulesetXML = try workspace.writeFile(
        "custom-ruleset.xml",
        content: """
        <?xml version="1.0"?>
        <ruleset name="Custom">
            <exclude-pattern>**/Generated/*.swift</exclude-pattern>
            <rule ref="rulesets/design.xml/DevelopmentCodeFragment"/>
            <rule ref="rulesets/unusedcode.xml/UnusedLocalVariable"/>
        </ruleset>
        """
    )

    let reportPath = workspace.path("nested/reports/out.json")
    let reportResult = CommandLineTool.execute(
        arguments: [
            workspace.path("Sources"),
            "json",
            rulesetXML,
            "--report-file=\(reportPath)",
            "--strict",
        ]
    )
    #expect(reportResult.exitCode == CLIExitCode.violation)
    #expect(reportResult.stdout.isEmpty)
    let fileText = try String(contentsOfFile: reportPath, encoding: .utf8)
    #expect(fileText.contains("DevelopmentCodeFragment"))
    #expect(fileText.contains("UnusedLocalVariable"))
    #expect(!fileText.contains("Ignored.swift"))

    let colored = CommandLineTool.execute(arguments: [kept, "text", "design", "--color"])
    #expect(colored.exitCode == CLIExitCode.violation)
    #expect(utf8String(colored.stdout).contains("\u{001B}["))

    let onlyLocal = CommandLineTool.execute(
        arguments: [kept, "json", "design,unusedcode", "--only=UnusedLocalVariable"]
    )
    #expect(onlyLocal.exitCode == CLIExitCode.violation)
    let onlyText = utf8String(onlyLocal.stdout)
    #expect(onlyText.contains("UnusedLocalVariable"))
    #expect(!onlyText.contains("DevelopmentCodeFragment"))
    #expect(!onlyText.contains("UnusedFormalParameter"))

    let disabledDebug = CommandLineTool.execute(
        arguments: [kept, "json", "design", "--disable", "DevelopmentCodeFragment"]
    )
    #expect(disabledDebug.exitCode == CLIExitCode.success)

    let priorityFiltered = CommandLineTool.execute(
        arguments: [kept, "json", "design,unusedcode", "--minimumpriority=2", "--maximum-priority", "2"]
    )
    #expect(priorityFiltered.exitCode == CLIExitCode.violation)
    let priorityText = utf8String(priorityFiltered.stdout)
    #expect(priorityText.contains("DevelopmentCodeFragment"))
    #expect(!priorityText.contains("UnusedLocalVariable"))

    let warningResult = CommandLineTool.execute(
        arguments: [kept, "text", "design", "--enable", "NoSuchRule", "-v"]
    )
    #expect(warningResult.exitCode == CLIExitCode.success)
    let warningStderr = utf8String(warningResult.stderr)
    #expect(warningStderr.contains("warning: "))
    #expect(warningStderr.contains("NoSuchRule"))
}

@Test func realBinaryEndToEndCleanViolatingMalformedAndSelfAnalysis() throws {
    let workspace = try TemporaryWorkspace()
    defer { workspace.cleanup() }

    let clean = try workspace.writeFile(
        "Clean.swift",
        content: """
        struct Adder {
            func add(_ lhs: Int, _ rhs: Int) -> Int {
                lhs + rhs
            }
        }
        """
    )
    let violating = try workspace.writeFile(
        "Violating.swift",
        content: """
        func noisy() {
            print("noisy")
        }
        """
    )
    let malformed = try workspace.writeFile(
        "Malformed.swift",
        content: "struct Broken { func x( }\n"
    )

    let cleanRun = try runRealBinary(arguments: [clean, "text", "design,unusedcode,codesize"])
    #expect(cleanRun.exitCode == CLIExitCode.success)
    #expect(cleanRun.stdout.isEmpty)
    #expect(cleanRun.stderr.isEmpty)

    let textViolation = try runRealBinary(arguments: [violating, "text", "design"])
    #expect(textViolation.exitCode == CLIExitCode.violation)
    #expect(textViolation.stdout.contains("Violating.swift"))

    let jsonViolation = try runRealBinary(arguments: [violating, "json", "design"])
    #expect(jsonViolation.exitCode == CLIExitCode.violation)
    let jsonObject = try #require(
        try JSONSerialization.jsonObject(with: Data(jsonViolation.stdout.utf8)) as? [String: Any]
    )
    let files = try #require(jsonObject["files"] as? [[String: Any]])
    #expect(files.count == 1)

    let sarifViolation = try runRealBinary(arguments: [violating, "sarif", "design"])
    #expect(sarifViolation.exitCode == CLIExitCode.violation)
    let sarifObject = try #require(
        try JSONSerialization.jsonObject(with: Data(sarifViolation.stdout.utf8)) as? [String: Any]
    )
    #expect(sarifObject["version"] as? String == "2.1.0")
    let runs = try #require(sarifObject["runs"] as? [[String: Any]])
    let results = try #require(runs.first?["results"] as? [[String: Any]])
    #expect(!results.isEmpty)

    let malformedRun = try runRealBinary(arguments: [malformed, "text", "design"])
    #expect(malformedRun.exitCode == CLIExitCode.processingError)

    let selfRun = try runRealBinary(
        arguments: ["Sources", "text", "design,unusedcode,codesize", "--ignore-tests"],
        currentDirectory: packageRootURL()
    )
    #expect(selfRun.exitCode == CLIExitCode.success, "Self-analysis failed: \(selfRun.stdout)\n\(selfRun.stderr)")
    #expect(selfRun.stdout.isEmpty)
    #expect(selfRun.stderr.isEmpty)
}
