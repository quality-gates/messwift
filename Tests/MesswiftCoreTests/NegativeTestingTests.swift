import Foundation
import MesswiftCore
import Testing

private func makeNegTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("messwift-neg-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func cliRejectsMalformedInputsHandlesNonUTF8AndSymlinkLoopsAndAppliesReferencedExcludePatterns() throws {
    let dir = try makeNegTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Non-UTF8 .swift file produces clean exit 3 across text, json, and sarif
    let badUTF8 = dir.appendingPathComponent("BadUTF8.swift")
    try Data([0x66, 0x75, 0x6E, 0x63, 0x20, 0x66, 0x28, 0x29, 0x20, 0x7B, 0xFF, 0xFE, 0x7D, 0x0A]).write(to: badUTF8)
    for format in ["text", "json", "sarif"] {
        let result = CommandLineTool.execute(arguments: [badUTF8.path, format, "design"])
        #expect(result.exitCode == CLIExitCode.processingError)
        #expect(!result.stdout.isEmpty)
    }

    // 2. UTF-8 BOM file parses and flags violation cleanly
    let bomFile = dir.appendingPathComponent("BOM.swift")
    var bomBytes = Data([0xEF, 0xBB, 0xBF])
    bomBytes.append(Data("func f() { print(1) }\n".utf8))
    try bomBytes.write(to: bomFile)
    let bomResult = CommandLineTool.execute(arguments: [bomFile.path, "text", "design"])
    let bomOut = try #require(String(data: bomResult.stdout, encoding: .utf8))
    #expect(bomResult.exitCode == CLIExitCode.violation)
    #expect(bomOut.contains("DevelopmentCodeFragment"))

    // 3. Symlink loop and broken symlink terminate cleanly without hanging or crashing
    let loopRoot = dir.appendingPathComponent("loop-root", isDirectory: true)
    let subDir = loopRoot.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    try Data("func ok() {}\n".utf8).write(to: subDir.appendingPathComponent("Clean.swift"))
    try FileManager.default.createSymbolicLink(at: subDir.appendingPathComponent("back"), withDestinationURL: loopRoot)
    try FileManager.default.createSymbolicLink(
        at: subDir.appendingPathComponent("dangling.swift"),
        withDestinationURL: dir.appendingPathComponent("does-not-exist.swift")
    )
    let loopResult = CommandLineTool.execute(arguments: [loopRoot.path, "text", "swift"])
    #expect(loopResult.exitCode == CLIExitCode.success)

    // 4. --reportfile pointing to an existing directory fails cleanly with exit 1
    let existingDir = dir.appendingPathComponent("existing-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)
    let dirReportResult = CommandLineTool.execute(arguments: [bomFile.path, "json", "design", "--reportfile", existingDir.path])
    #expect(dirReportResult.exitCode == CLIExitCode.error)
    #expect(!dirReportResult.stderr.isEmpty)

    // 5. Referenced XML ruleset <exclude-pattern> and glob metacharacter directory end-to-end
    let xmlRoot = dir.appendingPathComponent("xml-root", isDirectory: true)
    let genDir = xmlRoot.appendingPathComponent("weird[1](a)+dir", isDirectory: true)
    try FileManager.default.createDirectory(at: genDir, withIntermediateDirectories: true)
    try Data("func generated() { print(1) }\n".utf8).write(to: genDir.appendingPathComponent("Auto.swift"))

    let innerXML = dir.appendingPathComponent("inner.xml")
    try Data(
        """
        <ruleset name="Inner">
          <exclude-pattern>**/*weird[1](a)+dir*/**</exclude-pattern>
          <rule ref="rulesets/design.xml/DevelopmentCodeFragment"/>
        </ruleset>
        """.utf8
    ).write(to: innerXML)

    let outerXML = dir.appendingPathComponent("outer.xml")
    try Data(
        """
        <ruleset name="Outer">
          <rule ref="inner.xml"/>
        </ruleset>
        """.utf8
    ).write(to: outerXML)

    let xmlResult = CommandLineTool.execute(arguments: [xmlRoot.path, "text", outerXML.path])
    #expect(xmlResult.exitCode == CLIExitCode.success)
    #expect(xmlResult.stdout.isEmpty)

    // 6. Invalid CLI flags, values, and missing paths fail cleanly with exit 1
    let badInvocations: [[String]] = [
        [],
        [bomFile.path, "text"],
        [bomFile.path, "unknownfmt", "design"],
        [bomFile.path, "text", "design", "--unknown-flag"],
        [bomFile.path, "text", "design", "--minimumpriority", "-1"],
        [bomFile.path, "text", "design", "--maximumpriority", "abc"],
        [bomFile.path, "text", "design", "--reportfile"],
        [dir.appendingPathComponent("no-such-file.swift").path, "text", "design"],
    ]
    for args in badInvocations {
        let res = CommandLineTool.execute(arguments: args)
        #expect(res.exitCode == CLIExitCode.error, "Expected exit 1 for args: \(args)")
        #expect(!res.stderr.isEmpty)
    }
}

@Test func negativeSwiftInteractionsPreventFalsePositivesAndFalseNegatives() throws {
    let source = """
    @propertyWrapper
    struct Wrap<T> {
        var wrappedValue: T
        var projectedValue: T { wrappedValue }
    }

    struct Combined {
        @Wrap private var `default` = 1
        private let peerVal: Int
        private var writeOnlyPeer: Int = 0
        private func `return`() -> Int { self.default }
        private func deadSelfOnly(_ n: Int) -> Int {
            n <= 0 ? 0 : (self.deadSelfOnly)(n - 1)
        }

        init(peerVal: Int) { self.peerVal = peerVal }

        static func compare(_ lhs: Combined, _ rhs: inout Combined) -> Bool {
            rhs.writeOnlyPeer = 9
            return (lhs).peerVal == (rhs).peerVal && (lhs).return() == (rhs).return()
        }

        func readWrapped() -> Int {
            (self).$default
        }
    }
    """

    let loaded = try RulesetLoader.load(spec: "design,unusedcode")
    let report = Analyzer.analyze(
        sources: [(path: "Sources/Neg/Combined.swift", source: source)],
        rules: loaded.rules
    )
    #expect(report.errors.isEmpty)
    #expect(report.violations.map(\.rule) == ["UnusedPrivateField", "UnusedPrivateMethod"])
    #expect(report.violations.map(\.description) == [
        "Avoid unused private fields such as 'writeOnlyPeer'.",
        "Avoid unused private methods such as 'deadSelfOnly'.",
    ])
}
