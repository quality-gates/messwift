import Foundation
import SwiftDiagnostics
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

public enum SourceParser {
    public static func parse(source: String, path: String) -> Result<FileFacts, ProcessingError> {
        let tree = Parser.parse(source: source)
        let diagnostics = ParseDiagnosticsGenerator.diagnostics(for: tree)
        let converter = SourceLocationConverter(fileName: path, tree: tree)

        if let firstError = diagnostics.first(where: { $0.diagMessage.severity == .error }) {
            let location = firstError.location(converter: converter)
            let message = "\(location.line):\(location.column): \(firstError.message)"
            return .failure(ProcessingError(file: path, message: message))
        }

        let effectiveLOC = EffectiveLOC(tree: tree, converter: converter)
        let module = inferModule(from: path)
        let context = ExtractionContext(
            path: path,
            module: module,
            converter: converter,
            effectiveLOC: effectiveLOC
        )
        let facts = DeclarationExtractor.extract(tree: tree, context: context)
        return .success(facts)
    }

    public static func parseFile(at path: String) -> Result<FileFacts, ProcessingError> {
        do {
            let source = try String(contentsOfFile: path, encoding: .utf8)
            return parse(source: source, path: path)
        } catch {
            return .failure(ProcessingError(file: path, message: error.localizedDescription))
        }
    }

    public static func inferModule(from path: String) -> String {
        let components = path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." }

        if let anchorIndex = components.lastIndex(where: { $0 == "Sources" || $0 == "Tests" }),
           anchorIndex + 2 < components.count {
            return components[anchorIndex + 1]
        }

        if components.count >= 2 {
            return components[components.count - 2]
        }
        return "default"
    }
}
