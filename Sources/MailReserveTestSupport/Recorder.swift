// Recorder.swift — a thread-safe list that test doubles append to (requested sleeps, progress lines).

import Foundation

public final class Recorder<Value: Sendable>: @unchecked Sendable {
    // @unchecked: all access to `stored` goes through `lock`.
    private let lock = NSLock()
    private var stored: [Value] = []

    public init() {}

    public func append(_ value: Value) {
        lock.withLock { stored.append(value) }
    }

    public var values: [Value] {
        lock.withLock { stored }
    }
}
