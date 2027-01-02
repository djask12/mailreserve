// ParallelFileReader.swift — reads many .eml files at once. Reading is the slow part of going through
// an archive (a NAS gives tens of files a second), and several readers together get more out of it.
//
// The readers are threads of their own: blocking file reads would otherwise hold up Swift's shared
// threads, and with them the rest of the app.

import Foundation

struct ParallelFileReader: Sendable {
    var readers = 8
    /// The most file data held in memory at once. A single bigger file is still read, alone.
    var bytesInFlight: Int64 = 64_000_000

    /// Reads the file of each item and hands it to `transform`, on the reader threads. Results come in
    /// no particular order. Cancelling the task skips the files not started yet.
    func read<Item: Sendable, Output: Sendable>(
        _ items: [Item], url: @escaping @Sendable (Item) -> URL, size: @escaping @Sendable (Item) -> Int64,
        transform: @escaping @Sendable (Item, Data) -> Output
    ) async -> (outputs: [Output], failures: [(item: Item, reason: String)]) {
        let results = Results<Item, Output>()
        let gate = ByteGate(limit: bytesInFlight)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = readers
        queue.qualityOfService = .utility
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                for item in items {
                    queue.addOperation {
                        let bytes = size(item)
                        gate.enter(bytes)
                        defer { gate.leave(bytes) }
                        guard !results.isStopped else { return }
                        do {
                            // Without this, macOS keeps each file's temporary memory until the whole batch is done.
                            try Self.withPool { results.add(transform(item, try Data(contentsOf: url(item)))) }
                        } catch {
                            results.fail(item, (error as NSError).localizedDescription)
                        }
                    }
                }
                queue.addBarrierBlock { continuation.resume() }
            }
        } onCancel: {
            results.stop()
        }
        return (results.outputs, results.failures)
    }

    private static func withPool(_ body: () throws -> Void) throws {
        #if canImport(Darwin)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }
}

/// What the reader threads have produced so far.
private final class Results<Item: Sendable, Output: Sendable>: @unchecked Sendable {
    // @unchecked: everything is only touched while holding `lock`.
    private let lock = NSLock()
    private var found: [Output] = []
    private var failed: [(item: Item, reason: String)] = []
    private var stopped = false

    var outputs: [Output] { lock.withLock { found } }
    var failures: [(item: Item, reason: String)] { lock.withLock { failed } }
    var isStopped: Bool { lock.withLock { stopped } }

    func add(_ output: Output) { lock.withLock { found.append(output) } }
    func fail(_ item: Item, _ reason: String) { lock.withLock { failed.append((item, reason)) } }
    func stop() { lock.withLock { stopped = true } }
}

/// Makes readers wait while too much file data is in memory.
private final class ByteGate: @unchecked Sendable {
    // @unchecked: `used` is only touched while holding `condition`.
    private let condition = NSCondition()
    private let limit: Int64
    private var used: Int64 = 0

    init(limit: Int64) { self.limit = limit }

    func enter(_ bytes: Int64) {
        condition.lock()
        while used > 0, used + bytes > limit { condition.wait() }
        used += bytes
        condition.unlock()
    }

    func leave(_ bytes: Int64) {
        condition.lock()
        used -= bytes
        condition.broadcast()
        condition.unlock()
    }
}
