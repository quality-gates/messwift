import Foundation

enum ParallelFileParser {
    // The syntax walkers recurse, and a secondary thread has a small default stack.
    // This size is more than the largest main thread stack that macOS permits.
    private static let workerStackSize = 64 << 20

    static func parse(paths: [String]) -> [Result<FileFacts, ProcessingError>] {
        let workerCount = min(ProcessInfo.processInfo.activeProcessorCount, paths.count)
        guard workerCount > 1 else {
            return paths.map(SourceParser.parseFile(at:))
        }

        let queue = ParseQueue(paths: paths)
        let group = DispatchGroup()
        for _ in 0..<workerCount {
            group.enter()
            let worker = Thread {
                queue.drain()
                group.leave()
            }
            worker.stackSize = workerStackSize
            worker.start()
        }
        group.wait()
        return queue.results()
    }
}

// The lock protects all mutable state.
private final class ParseQueue: @unchecked Sendable {
    private let paths: [String]
    private let lock = NSLock()
    private var nextIndex = 0
    private var slots: [Result<FileFacts, ProcessingError>?]

    init(paths: [String]) {
        self.paths = paths
        slots = Array(repeating: nil, count: paths.count)
    }

    func drain() {
        while let index = claim() {
            let result = SourceParser.parseFile(at: paths[index])
            lock.withLock { slots[index] = result }
        }
    }

    func results() -> [Result<FileFacts, ProcessingError>] {
        lock.withLock { slots.map { $0! } }
    }

    private func claim() -> Int? {
        lock.withLock {
            guard nextIndex < paths.count else { return nil }
            defer { nextIndex += 1 }
            return nextIndex
        }
    }
}
