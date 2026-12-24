import Foundation
import MesswiftCore
import Testing

@Test func selfAnalysisSourcesPassAllDefaultCodeSizeRules() throws {
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let sourcesDir = packageRoot.appendingPathComponent("Sources")
    let enumerator = try #require(
        FileManager.default.enumerator(at: sourcesDir, includingPropertiesForKeys: nil)
    )

    var swiftFiles: [String] = []
    for case let url as URL in enumerator where url.pathExtension == "swift" {
        swiftFiles.append(url.path)
    }
    swiftFiles.sort()

    #expect(swiftFiles.count >= 15, "Expected at least 15 Swift source files under Sources/, found \(swiftFiles.count)")

    let rules = RuleCatalog.defaultRules(for: "codesize")
    #expect(rules.count == 13)

    let report = Analyzer.analyzeFiles(paths: swiftFiles, rules: rules)
    #expect(report.errors.isEmpty, "Self-analysis encountered parse errors: \(report.errors)")
    #expect(report.violations.isEmpty, "Self-analysis reported codesize violations: \(report.violations)")
}
