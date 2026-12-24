import Foundation
import MesswiftCore
import Testing

private func allSourceSwiftFiles() throws -> [String] {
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
    return swiftFiles
}

@Test func selfAnalysisSourcesPassAllDefaultDesignUnusedCodeAndCodeSizeRules() throws {
    let swiftFiles = try allSourceSwiftFiles()
    #expect(swiftFiles.count >= 19, "Expected at least 19 Swift source files under Sources/, found \(swiftFiles.count)")

    let codeSizeRules = RuleCatalog.defaultRules(for: "codesize")
    let designRules = RuleCatalog.defaultRules(for: "design")
    let unusedCodeRules = RuleCatalog.defaultRules(for: "unusedcode")
    let allRules = codeSizeRules + designRules + unusedCodeRules

    #expect(codeSizeRules.count == 13)
    #expect(designRules.count == 8)
    #expect(unusedCodeRules.count == 4)
    #expect(allRules.count == 25)

    let report = Analyzer.analyzeFiles(paths: swiftFiles, rules: allRules)
    #expect(report.errors.isEmpty, "Self-analysis encountered parse errors: \(report.errors)")
    #expect(report.violations.isEmpty, "Self-analysis reported violations: \(report.violations)")
}

@Test func selfAnalysisSourcesPassSwiftAndOpinionatedPresets() throws {
    let swiftFiles = try allSourceSwiftFiles()
    let swiftRules = RuleCatalog.defaultRules(for: "swift")
    let opinionatedRules = RuleCatalog.defaultRules(for: "opinionated")

    #expect(swiftRules.count == 21)
    #expect(opinionatedRules.count == 4)

    let swiftReport = Analyzer.analyzeFiles(paths: swiftFiles, rules: swiftRules)
    #expect(swiftReport.errors.isEmpty, "Swift preset parse errors: \(swiftReport.errors)")
    #expect(swiftReport.violations.isEmpty, "Swift preset violations: \(swiftReport.violations)")

    let opinionatedReport = Analyzer.analyzeFiles(paths: swiftFiles, rules: opinionatedRules)
    #expect(opinionatedReport.errors.isEmpty, "Opinionated preset parse errors: \(opinionatedReport.errors)")
    #expect(opinionatedReport.violations.isEmpty, "Opinionated preset violations: \(opinionatedReport.violations)")
}
