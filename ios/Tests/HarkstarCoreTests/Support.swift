import Foundation
@testable import HarkstarCore

/// What the unit tests share: an in-memory disk that counts and can fail, a log that keeps its
/// warnings, and transports that answer as a test needs.

struct DiskFull: Error, CustomStringConvertible {
    var description: String { "ENOSPC (No space left on device)" }
}

/// Counts what is written; fails the next `failNext` log writes.
class CountingStorage: Storage, @unchecked Sendable {
    var state: String?
    var log = ""
    var written = 0
    var failNext = 0
    var stateSaves = 0
    var rewrites = 0
    var failState = false
    var failLoad = false

    init(state: String? = nil) { self.state = state }

    func loadState() throws -> String? {
        if failLoad { throw DiskFull() }
        return state
    }

    func saveState(_ value: String) throws {
        if failState { throw DiskFull() }
        state = value
        written += value.count
        stateSaves += 1
    }

    func readLog(_ line: (String) -> Void) throws {
        if failLoad { throw DiskFull() }
        log.components(separatedBy: "\n").forEach(line)
    }

    func appendLog(_ text: String) throws {
        if failNext > 0 {
            failNext -= 1
            throw DiskFull()
        }
        log += text
        written += text.count
    }

    func replaceLog(_ text: String) throws {
        rewrites += 1
        if failNext > 0 {
            failNext -= 1
            throw DiskFull()
        }
        log = text
        written += text.count
    }
}

final class KeptLog: Log, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    var warnings: [String] { lock.lock(); defer { lock.unlock() }; return kept }
    func debug(_ message: String) {}
    func warn(_ message: String) { lock.lock(); kept.append(message); lock.unlock() }
}

struct Offline: Transport {
    func post(url: String, apiKey: String, body: Data, gzip: Bool, timeoutMillis: Int64) async -> Answer { .none }
}

/// One event as the server saw it.
struct Seen: CustomStringConvertible {
    let json: [String: Any]
    var name: String { json["event"] as? String ?? json["type"] as? String ?? "?" }
    var user: String? { json["user_id"] as? String }
    var anonymous: String? { json["anonymous_id"] as? String }
    var description: String { "\(name):\(user ?? "-"):\(anonymous ?? "-")" }
}

/// Accepts everything — after `delayMillis`, so calls can be made while a flush is out — and keeps
/// each request's events.
final class SlowServer: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [[Seen]] = []
    private var bodies: [String] = []
    let delayMillis: UInt64

    init(delayMillis: UInt64 = 200) { self.delayMillis = delayMillis }

    var requests: [[Seen]] { lock.lock(); defer { lock.unlock() }; return kept }
    var lastBody: String? { lock.lock(); defer { lock.unlock() }; return bodies.last }
    var events: [Seen] { requests.flatMap { $0 } }

    func post(url: String, apiKey: String, body: Data, gzip: Bool, timeoutMillis: Int64) async -> Answer {
        if delayMillis > 0 { try? await Task.sleep(nanoseconds: delayMillis * 1_000_000) }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        keep((object?["batch"] as? [[String: Any]] ?? []).map(Seen.init), String(decoding: body, as: UTF8.self))
        return Answer(status: 202, retryAfterSeconds: nil, body: "{}")
    }

    private func keep(_ batch: [Seen], _ body: String) {
        lock.lock()
        kept.append(batch)
        bodies.append(body)
        lock.unlock()
    }
}

struct FixedRandomness: Randomness {
    func nextDouble() -> Double { 0.5 }
}

func makeEngine(_ storage: Storage, transport: Transport = Offline(), log: Log = KeptLog(),
                flushAt: Int = .max, startOptedOut: Bool = false) throws -> Engine {
    try Engine(
        config: Configuration(apiKey: "pk_live_test", endpoint: "http://unused", flushAt: flushAt,
                              startOptedOut: startOptedOut),
        device: FixedDevice(platform: "ios", appVersion: "3.1.0", osVersion: "18.1", model: "iPhone16,2",
                            locale: "en-US", timezone: "Asia/Dhaka"),
        library: LibraryInfo(name: "harkstar-ios", version: "0.0.0-test"),
        transport: transport,
        storage: storage,
        clock: SystemClock(),
        ids: RandomIds(),
        random: FixedRandomness(),
        log: log
    )
}

/// What the log holds, read back as a new run would.
func reloaded(_ storage: Storage) -> [String?] {
    let queue = QueueLog(storage: storage, log: KeptLog())
    try? queue.load()
    return queue.items().map { $0.event.event }
}

func reloadedItems(_ storage: Storage) -> [Queued] {
    let queue = QueueLog(storage: storage, log: KeptLog())
    try? queue.load()
    return queue.items()
}
