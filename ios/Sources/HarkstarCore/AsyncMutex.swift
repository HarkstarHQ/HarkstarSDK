import Foundation

/// One holder at a time, waited for without blocking a thread: what keeps flushes from overlapping
/// while each waits on the network. First come, first served.
package final class AsyncMutex: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    package init() {}

    package func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if held {
                waiting.append(continuation)
                lock.unlock()
            } else {
                held = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    package func release() {
        lock.lock()
        if waiting.isEmpty {
            held = false
            lock.unlock()
        } else {
            // Handed straight to the next in line: it stays held.
            let next = waiting.removeFirst()
            lock.unlock()
            next.resume()
        }
    }
}
