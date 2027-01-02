import SwiftSyntax

// Reports use physical lines and UTF-8 columns, not #sourceLocation mappings.
struct PhysicalLines {
    private var starts = [0]
    var count: Int { starts.count }

    init(converter: SourceLocationConverter, end: AbsolutePosition) {
        let lines = converter.location(for: end).line
        starts = (1...lines).map { converter.position(ofLine: $0, column: 1).utf8Offset }
    }

    init(_ source: String) {
        var text = source
        text.withUTF8 { collect($0) }
    }

    private mutating func collect(_ bytes: UnsafeBufferPointer<UInt8>) {
        var offset = 0
        var afterCR = false
        for byte in bytes {
            offset += 1
            if byte == 10 && afterCR {
                starts[starts.count - 1] = offset
            } else if byte == 10 || byte == 13 {
                starts.append(offset)
            }
            afterCR = byte == 13
        }
    }

    func start(of line: Int) -> AbsolutePosition {
        AbsolutePosition(utf8Offset: line <= count ? starts[line - 1] : Int.max)
    }

    func location(for position: AbsolutePosition) -> (line: Int, column: Int) {
        let offset = position.utf8Offset
        var low = 1
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= offset {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return (low, offset - starts[low - 1] + 1)
    }
}
