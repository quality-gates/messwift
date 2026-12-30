import SwiftSyntax

public struct EffectiveLOC: Sendable {
    private let prefixSums: [Int]

    public init(tree: SourceFileSyntax, converter: SourceLocationConverter) {
        let totalLines = max(converter.location(for: tree.endPosition).line, 1)
        let marker = CodeLineMarker(converter: converter, totalLines: totalLines)
        marker.walk(tree)
        let hasCode = marker.hasCode

        var sums = Array(repeating: 0, count: totalLines + 1)
        for line in 1...totalLines {
            sums[line] = sums[line - 1] + (hasCode[line] ? 1 : 0)
        }
        self.prefixSums = sums
    }

    public var totalEffectiveLines: Int {
        prefixSums.last ?? 0
    }

    public func count(from beginLine: Int, to endLine: Int) -> Int {
        let maxLine = prefixSums.count - 1
        let low = max(1, beginLine)
        let high = min(maxLine, endLine)
        guard low <= high else { return 0 }
        return prefixSums[high] - prefixSums[low - 1]
    }
}

private final class CodeLineMarker: SyntaxVisitor {
    private let converter: SourceLocationConverter
    private(set) var hasCode: [Bool]

    init(converter: SourceLocationConverter, totalLines: Int) {
        self.converter = converter
        self.hasCode = Array(repeating: false, count: totalLines + 1)
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
        let lowerBound = token.positionAfterSkippingLeadingTrivia
        let upperBound = token.endPositionBeforeTrailingTrivia
        guard lowerBound < upperBound else { return .skipChildren }

        let startLoc = converter.location(for: lowerBound)
        let endLoc = converter.location(for: upperBound)
        let startLine = max(1, startLoc.line)
        let adjustedEnd = (endLoc.column == 1 && endLoc.line > startLine)
            ? endLoc.line - 1
            : endLoc.line
        let endLine = min(hasCode.count - 1, max(startLine, adjustedEnd))

        for line in startLine...endLine {
            hasCode[line] = true
        }
        return .skipChildren
    }
}
