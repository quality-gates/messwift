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
        let results = sources.map { SourceParser.parse(source: $0.source, path: $0.path) }
        return evaluate(results: results, rules: rules)
    }

    public static func analyzeFiles(
        paths: [String],
        rules: [ConfiguredRule]
    ) -> AnalysisReport {
        evaluate(results: ParallelFileParser.parse(paths: paths), rules: rules)
    }

    private static func evaluate(
        results: [Result<FileFacts, ProcessingError>],
        rules: [ConfiguredRule]
    ) -> AnalysisReport {
        var files: [FileFacts] = []
        var errors: [ProcessingError] = []

        for result in results {
            switch result {
            case .success(let facts):
                files.append(facts)
            case .failure(let error):
                errors.append(error)
            }
        }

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
