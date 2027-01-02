@_spi(RawSyntax) import SwiftSyntax

public struct EffectiveLOC: Sendable {
    private let prefixSums: [Int]

    public init(tree: SourceFileSyntax, converter: SourceLocationConverter) {
        let lines = PhysicalLines(converter: converter, end: tree.endPosition)
        self.init(hasCode: SourceIndexBuilder(tree: tree, lines: lines, extractPaths: false).hasCode)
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
    let converter: PhysicalLines
    fileprivate let source: String.UTF8View
    let effectiveLOC: EffectiveLOC
    let runs = PostfixRuns()
    var memberPaths = TypeAliasPathResolver.MemberPaths()
    let targets: SyntaxTargets
    fileprivate let tokenStarts: [AbsolutePosition: AbsolutePosition]

    fileprivate var receiverOffset = 0
    fileprivate var receiverBytes: [UInt8] = []

    static func build(tree: SourceFileSyntax, source: String) -> SourceIndex {
        SourceIndexBuilder(tree: tree, lines: PhysicalLines(source)).index(source: source)
    }

    // The scanner visits the outer call first. Nested receivers share that range, not the whole file.
    mutating func receiver(_ expression: ExprSyntax) -> ArraySlice<UInt8> {
        let lower = start(of: expression).utf8Offset
        let upper = expression.endPositionBeforeTrailingTrivia.utf8Offset
        return receiver(from: lower, to: upper)
    }

    mutating func receiver(from lower: Int, to upper: Int) -> ArraySlice<UInt8> {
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

private struct SourceIndexBuilder {
    private let converter: PhysicalLines
    private var line = 1
    private var nextLine: AbsolutePosition
    private(set) var hasCode: [Bool]
    private var declarationOffsets: [Int] = []
    private var referenceOffsets: [Int] = []
    private var paths: [Int: MemberPath] = [:]
    private var pathStart: Int?
    private var tokenStarts: [AbsolutePosition: AbsolutePosition] = [:]

    private let extractPaths: Bool

    init(tree: SourceFileSyntax, lines: PhysicalLines, extractPaths: Bool = true) {
        self.extractPaths = extractPaths
        self.converter = lines
        self.nextLine = lines.start(of: 2)
        self.hasCode = Array(repeating: false, count: lines.count + 1)
        // Raw layout iterators borrow storage from the tree.
        withExtendedLifetime(tree) { walk(tree.raw, from: tree.position.utf8Offset) }
    }

    func index(source: String) -> SourceIndex {
        SourceIndex(
            converter: converter,
            source: source.utf8,
            effectiveLOC: EffectiveLOC(hasCode: hasCode),
            targets: SyntaxTargets(
                declarations: SyntaxPositions(offsets: declarationOffsets),
                references: SyntaxPositions(offsets: referenceOffsets),
                paths: paths
            ),
            tokenStarts: tokenStarts
        )
    }

    private mutating func walk(_ root: RawSyntax, from start: Int) {
        guard let children = root.layoutView?.children else { return }
        var stack = [children.makeIterator()]
        var offset = start
        while !stack.isEmpty {
            guard let next = stack[stack.count - 1].next() else {
                stack.removeLast()
                continue
            }
            guard let node = next else { continue }
            if let layout = node.layoutView {
                if takePath(node, at: offset) {
                    offset += node.byteLength
                    continue
                }
                record(node.kind, at: offset)
                stack.append(layout.children.makeIterator())
            } else if let token = node.tokenView, token.presence == .present {
                let position = AbsolutePosition(utf8Offset: offset)
                let lower = offset + token.leadingTriviaByteLength
                offset += node.byteLength
                mark(position, start: lower, end: offset - token.trailingTriviaByteLength)
            }
        }
    }

    private mutating func takePath(_ node: RawSyntax, at offset: Int) -> Bool {
        // A failed path and all its receiver prefixes share a start. Try it only once.
        guard extractPaths, pathStart != offset, node.kind == .functionCallExpr || node.kind == .memberAccessExpr else { return false }
        pathStart = offset
        guard let path = MemberPath(node, start: offset) else { return false }
        record(.memberAccessExpr, at: offset)
        paths[offset] = path
        mark(AbsolutePosition(utf8Offset: offset), start: path.start, end: path.start + 1)
        for link in path.links.reversed() {
            let dot = link.offset - 1
            mark(AbsolutePosition(utf8Offset: dot), start: dot, end: dot + 1)
        }
        return true
    }

    private mutating func record(_ kind: SyntaxKind, at offset: Int) {
        switch kind {
        case .functionDecl, .structDecl, .classDecl, .enumDecl, .actorDecl, .protocolDecl:
            declarationOffsets.append(offset)
        case .memberAccessExpr, .keyPathExpr, .sequenceExpr, .infixOperatorExpr, .inOutExpr:
            if referenceOffsets.last != offset {
                referenceOffsets.append(offset)
            }
        default:
            break
        }
    }

    private mutating func mark(_ position: AbsolutePosition, start: Int, end: Int) {
        let lowerBound = AbsolutePosition(utf8Offset: start)
        if lowerBound != position {
            tokenStarts[position] = lowerBound
        }
        let upperBound = AbsolutePosition(utf8Offset: end)
        guard lowerBound < upperBound else { return }

        while nextLine <= lowerBound {
            advanceLine()
        }
        hasCode[line] = true
        while nextLine < upperBound {
            advanceLine()
            hasCode[line] = true
        }
    }

    private mutating func advanceLine() {
        line += 1
        nextLine = converter.start(of: line + 1)
    }
}

struct SyntaxTargets {
    let declarations: SyntaxPositions
    let references: SyntaxPositions
    let paths: [Int: MemberPath]
}

struct SyntaxPositions {
    let offsets: [Int]

    func contains(in node: some SyntaxProtocol) -> Bool {
        let start = node.position.utf8Offset
        var low = 0
        var high = offsets.count
        while low < high {
            let mid = (low + high) / 2
            if offsets[mid] < start {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low < offsets.count && offsets[low] < node.endPosition.utf8Offset
    }
}
