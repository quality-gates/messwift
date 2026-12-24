import Foundation
import MesswiftCore
import Testing

@Test func selfAnalysisSourcesPassAllDefaultDesignAndCodeSizeRules() throws {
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

    #expect(swiftFiles.count >= 18, "Expected at least 18 Swift source files under Sources/, found \(swiftFiles.count)")

    let codeSizeRules = RuleCatalog.defaultRules(for: "codesize")
    let designRules = RuleCatalog.defaultRules(for: "design")
    #expect(codeSizeRules.count == 13)
    #expect(designRules.count == 8)

    let report = Analyzer.analyzeFiles(paths: swiftFiles, rules: codeSizeRules + designRules)
    #expect(report.errors.isEmpty, "Self-analysis encountered parse errors: \(report.errors)")
    #expect(report.violations.isEmpty, "Self-analysis reported violations: \(report.violations)")
}
