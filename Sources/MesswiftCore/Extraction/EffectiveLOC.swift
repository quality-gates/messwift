import SwiftSyntax

public struct EffectiveLOC: Sendable {
    private let prefixSums: [Int]

    public init(tree: SourceFileSyntax, converter: SourceLocationConverter) {
        self.init(hasCode: SourceIndexBuilder(tree: tree, converter: converter).hasCode)
    }

    fileprivate init(hasCode: [Bool]) {
        let totalLines = hasCode.count - 1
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

struct SourceIndex {
    let converter: SourceLocationConverter
    fileprivate let source: String.UTF8View
    let effectiveLOC: EffectiveLOC
    let memberAliases: Set<String>
    fileprivate let tokenStarts: [AbsolutePosition: AbsolutePosition]

    fileprivate var receiverOffset = 0
    fileprivate var receiverBytes: [UInt8] = []

    static func build(tree: SourceFileSyntax, source: String, converter: SourceLocationConverter) -> SourceIndex {
        SourceIndexBuilder(tree: tree, converter: converter).index(source: source)
    }

    // The scanner visits the outer call first. Nested receivers share that range, not the whole file.
    mutating func receiver(_ expression: ExprSyntax) -> ArraySlice<UInt8> {
        let lower = start(of: expression).utf8Offset
        let upper = expression.endPositionBeforeTrailingTrivia.utf8Offset
        if lower < receiverOffset || upper > receiverOffset + receiverBytes.count {
            receiverOffset = lower
            let first = source.index(source.startIndex, offsetBy: lower)
            let last = source.index(first, offsetBy: upper - lower)
            receiverBytes = Array(source[first..<last])
        }
        return receiverBytes[(lower - receiverOffset)..<(upper - receiverOffset)]
    }

    func start(of node: some SyntaxProtocol) -> AbsolutePosition {
        tokenStarts[node.position] ?? node.position
    }
}

private final class SourceIndexBuilder: SyntaxVisitor {
    private let converter: SourceLocationConverter
    private var line = 1
    private var nextLine: AbsolutePosition
    private(set) var hasCode: [Bool]
    private var tokenStarts: [AbsolutePosition: AbsolutePosition] = [:]
    private var memberAliases: Set<String> = []

    init(tree: SourceFileSyntax, converter: SourceLocationConverter) {
        let totalLines = converter.location(for: tree.endPosition).line
        self.converter = converter
        self.nextLine = converter.position(ofLine: 2, column: 1)
        self.hasCode = Array(repeating: false, count: totalLines + 1)
        super.init(viewMode: .sourceAccurate)
        walk(tree)
    }

    func index(source: String) -> SourceIndex {
        SourceIndex(
            converter: converter,
            source: source.utf8,
            effectiveLOC: EffectiveLOC(hasCode: hasCode),
            memberAliases: memberAliases,
            tokenStarts: tokenStarts
        )
    }

    override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
        if node.parent?.is(MemberBlockItemSyntax.self) == true {
            memberAliases.insert(SyntaxHelpers.normalizedIdentifier(node.name.text))
        }
        return .visitChildren
    }

    override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
        let lowerBound = token.positionAfterSkippingLeadingTrivia
        if lowerBound != token.position {
            tokenStarts[token.position] = lowerBound
        }
        let upperBound = token.endPositionBeforeTrailingTrivia
        guard lowerBound < upperBound else { return .skipChildren }

        while nextLine <= lowerBound {
            advanceLine()
        }
        hasCode[line] = true
        while nextLine < upperBound {
            advanceLine()
            hasCode[line] = true
        }
        return .skipChildren
    }

    private func advanceLine() {
        line += 1
        nextLine = converter.position(ofLine: line + 1, column: 1)
    }
}
