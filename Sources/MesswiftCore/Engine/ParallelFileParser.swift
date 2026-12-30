import Foundation

enum ParallelFileParser {
    // The syntax walkers recurse, and a secondary thread has a small default stack.
    // This size is more than the largest main thread stack that macOS permits.
    private static let workerStackSize = 64 << 20

    static func parse(paths: [String]) -> [Result<FileFacts, ProcessingError>] {
        guard paths.count > 1 else {
            return paths.map(SourceParser.parseFile(at:))
        }

        let queue = ParseQueue(paths: paths)
        let started = DispatchSemaphore(value: 0)
        for _ in 0..<min(ProcessInfo.processInfo.activeProcessorCount, paths.count) {
            let worker = Thread {
                started.signal()
                queue.drain()
            }
            worker.stackSize = workerStackSize
            worker.start()
        }
        // Foundation does not report a thread that fails to start. Parse here if none starts.
        if started.wait(timeout: .now() + .seconds(5)) == .timedOut {
            queue.drain()
        }
        return queue.waitForResults()
    }
}

// The locks protect all mutable state and permit one open file at a time.
private final class ParseQueue: @unchecked Sendable {
    private let paths: [String]
    private let lock = NSLock()
    private let readLock = NSLock()
    private let unfinished = DispatchGroup()
    private var nextIndex = 0
    private var slots: [Result<FileFacts, ProcessingError>?]

    init(paths: [String]) {
        self.paths = paths
        slots = Array(repeating: nil, count: paths.count)
        for _ in paths {
            unfinished.enter()
        }
    }

    func drain() {
        while let index = claim() {
            let path = paths[index]
            let source = readLock.withLock { SourceParser.readFile(at: path) }
            let result = source.flatMap { SourceParser.parse(source: $0, path: path) }
            lock.withLock { slots[index] = result }
            unfinished.leave()
        }
    }

    func waitForResults() -> [Result<FileFacts, ProcessingError>] {
        unfinished.wait()
        return lock.withLock { slots.map { $0! } }
    }

    private func claim() -> Int? {
        lock.withLock {
            guard nextIndex < paths.count else { return nil }
            defer { nextIndex += 1 }
            return nextIndex
        }
    }
}
