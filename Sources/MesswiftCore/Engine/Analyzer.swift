public struct AnalysisReport: Sendable, Hashable {
    public let violations: [Violation]
    public let errors: [ProcessingError]

    public init(violations: [Violation] = [], errors: [ProcessingError] = []) {
        self.violations = violations
        self.errors = errors
    }
}

public enum Analyzer {
    public static func analyze(
        sources: [(path: String, source: String)],
        rules: [ConfiguredRule]
    ) -> AnalysisReport {
        var parsedFiles: [FileFacts] = []
        var errors: [ProcessingError] = []

        for entry in sources {
            switch SourceParser.parse(source: entry.source, path: entry.path) {
            case .success(let facts):
                parsedFiles.append(facts)
            case .failure(let error):
                errors.append(error)
            }
        }
        return evaluate(files: parsedFiles, errors: errors, rules: rules)
    }

    public static func analyzeFiles(
        paths: [String],
        rules: [ConfiguredRule]
    ) -> AnalysisReport {
        var parsedFiles: [FileFacts] = []
        var errors: [ProcessingError] = []

        for path in paths {
            switch SourceParser.parseFile(at: path) {
            case .success(let facts):
                parsedFiles.append(facts)
            case .failure(let error):
                errors.append(error)
            }
        }
        return evaluate(files: parsedFiles, errors: errors, rules: rules)
    }

    private static func evaluate(
        files: [FileFacts],
        errors: [ProcessingError],
        rules: [ConfiguredRule]
    ) -> AnalysisReport {
        let project = TypeMerger.merge(files: files)
        var violations: [Violation] = []

        for rule in rules {
            violations.append(contentsOf: runRule(rule, on: project))
        }

        violations.sort { lhs, rhs in
            (lhs.file, lhs.beginLine, lhs.rule, lhs.description)
                < (rhs.file, rhs.beginLine, rhs.rule, rhs.description)
        }
        return AnalysisReport(violations: violations, errors: errors)
    }

    private static func runRule(_ rule: ConfiguredRule, on project: ProjectFacts) -> [Violation] {
        let context = rule.context
        switch rule.evaluator {
        case .function(let evaluate):
            return project.allFunctions.flatMap { evaluate($0, context) }
        case .type(let evaluate):
            return project.types.flatMap { evaluate($0, context) }
        case .project(let evaluate):
            return evaluate(project, context)
        case .none:
            return []
        }
    }
}
