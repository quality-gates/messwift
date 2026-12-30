import Foundation
import MesswiftCore
import Testing

private func withSourceFiles(
    _ sources: [(name: String, source: String?)],
    body: ([String]) throws -> Void
) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("messwift-analyze-\(UUID().uuidString)")
        .appendingPathComponent("Sources/Sample")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let paths = try sources.map { entry in
        let url = directory.appendingPathComponent(entry.name)
        try entry.source?.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
    try body(paths)
}

private func longParameterFunction(_ index: Int) -> String {
    let parameters = (0..<12).map { "p\($0): Int" }.joined(separator: ", ")
    return "func wide\(index)(\(parameters)) {}\n"
}

private func padding(_ index: Int, lines: Int) -> String {
    (0..<lines).map { "let padding\(index)_\($0) = \($0)\n" }.joined()
}

@Test func analyzeFilesReportsErrorsInPathOrderAcrossManyFiles() throws {
    let count = 48
    let sources: [(name: String, source: String?)] = (0..<count).reversed().map { index in
        let name = "File\(100 + index).swift"
        switch index % 4 {
        case 0:
            return (name, padding(index, lines: index * 20) + "func broken( {\n")
        case 1:
            return (name, nil)
        default:
            return (name, padding(index, lines: (count - index) * 10) + longParameterFunction(index))
        }
    }
    let rule = try #require(RuleCatalog.configuredRule(named: "ExcessiveParameterList"))

    try withSourceFiles(sources) { paths in
        let report = Analyzer.analyzeFiles(paths: paths, rules: [rule])

        let failing = zip(paths, (0..<count).reversed()).filter { $0.1 % 4 < 2 }.map(\.0)
        #expect(report.errors.map(\.file) == failing)

        let analyzed = zip(paths, (0..<count).reversed()).filter { $0.1 % 4 >= 2 }
        #expect(report.violations.map(\.file) == analyzed.map(\.0).sorted())
        #expect(report.violations.map(\.functionName) == analyzed.reversed().map { "wide\($0.1)" })
    }
}

@Test func analyzeFilesAttributesMergedTypeToTheFirstPathThatDeclaresIt() throws {
    let fields = (0..<10).map { "    var field\($0) = 0\n" }.joined()
    let moreFields = (10..<20).map { "    var field\($0) = 0\n" }.joined()
    let slowFirst = padding(0, lines: 4000) + "struct Duplicate {\n\(fields)}\n"
    let fastSecond = "struct Duplicate {\n\(moreFields)}\n"
    let rule = try #require(RuleCatalog.configuredRule(named: "TooManyFields"))

    try withSourceFiles([("Zulu.swift", slowFirst), ("Alpha.swift", fastSecond)]) { paths in
        let report = Analyzer.analyzeFiles(paths: paths, rules: [rule])

        #expect(report.errors.isEmpty)
        #expect(report.violations.map(\.file) == [paths[0]])
    }
}

@Test func analyzeFilesAnalyzesAVeryLongChainedExpression() throws {
    let chain = String(repeating: "        .step()\n", count: 1300)
    let deep = "func build(_ builder: Builder) {\n    builder\n\(chain)}\n"
    let rule = try #require(RuleCatalog.configuredRule(named: "ExcessiveParameterList"))

    try withSourceFiles([("Deep.swift", deep), ("Wide.swift", longParameterFunction(0))]) { paths in
        let report = Analyzer.analyzeFiles(paths: paths, rules: [rule])

        #expect(report.errors.isEmpty)
        #expect(report.violations.map(\.file) == [paths[1]])
    }
}
