import Foundation

/// The queue, kept on disk as a log: each queued event is one line added to the end, and each removal
/// — a confirmed batch, events too old to send, the oldest dropped from a full queue — one more line.
/// So queueing an event costs one small write however long the queue is, where rewriting the whole
/// queue would cost megabytes per event on a phone that has been offline for days.
///
/// Lines that no longer describe a queued event pile up, and once they outnumber the queue the log is
/// rewritten with only what is queued: a cost spread over many events, not paid by each.
///
/// A record starts with a line break rather than ending with one, so a record cut short by a crash or
/// a power cut is followed by a clean line, and only that one record is lost; reading skips it.
///
/// Changes are kept in memory until `commit()`, which the engine calls after saving its state — so the
/// state is always on disk first, and when it cannot be saved the log is not written either
/// (`discard()`). The Kotlin library's `QueueLog`, line for line in behaviour.
///
/// Not thread-safe: the engine calls it with its state lock held.
package final class QueueLog {
    private struct Record: JSONRepresentable {
        var add: Queued?
        var remove: [String]?

        var json: JSONValue {
            var fields: [String: JSONValue] = [:]
            if let add { fields["add"] = add.json }
            if let remove { fields["remove"] = .array(remove.map(JSONValue.string)) }
            return .object(fields)
        }
    }

    // A short queue is not rewritten for every send: some garbage is allowed regardless.
    private static let minGarbage = 100
    // While writes keep failing, the most commits that pass before the log is rewritten again.
    private static let retryEvery = 100

    private let storage: Storage
    private let log: Log

    // In the order queued, and by message id.
    private var order: [String] = []
    private var events: [String: Queued] = [:]
    // Removed ids still in `order`, compacted away when they pile up.
    private var holes = 0
    private var removed: Set<String> = []

    // Records in the log that no longer describe a queued event.
    private var garbage = 0
    // What the next commit adds to the log.
    private var pending = ""
    // The next commit rewrites the log whole: too much garbage, a clear, or a damaged log.
    private var rewrite = false

    // A write failed, so the log may not match the queue. Rewriting it is tried again at the next
    // commit, then after 2, 4, 8 … and at most every 100 while it keeps failing.
    private var damaged = false
    private var failures = 0
    private var commitsUntilRetry = 0
    private var warned = false

    package init(storage: Storage, log: Log) {
        self.storage = storage
        self.log = log
    }

    package var count: Int { events.count }
    package var isEmpty: Bool { events.isEmpty }

    /// What is queued, oldest first.
    package func items() -> [Queued] { order.compactMap { events[$0] } }

    package func ids() -> Set<String> { Set(events.keys) }

    package func contains(_ id: String) -> Bool { events[id] != nil }

    /// The message ids of the `count` oldest events.
    package func oldest(_ count: Int) -> [String] {
        var result: [String] = []
        for id in order where events[id] != nil {
            if result.count == count { break }
            result.append(id)
        }
        return result
    }

    /// Reads the log written by an earlier run, a line at a time. Throws only `StorageUnavailable`: a
    /// log that is damaged or cannot be read for any other reason starts the queue empty.
    package func load() throws {
        var records = 0
        var unreadable = 0
        do {
            try storage.readLog { line in
                if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
                records += 1
                // JSONSerialization, not JSONDecoder: see Model.swift on reading floats back.
                guard let data = line.data(using: .utf8),
                      let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      record["add"] != nil || record["remove"] != nil else {
                    unreadable += 1
                    return
                }
                if let entry = record["add"] {
                    guard let add = Queued(json: entry) else {
                        unreadable += 1
                        return
                    }
                    insert(add)
                }
                (record["remove"] as? [String])?.forEach { drop($0) }
            }
        } catch let error as StorageUnavailable {
            throw error
        } catch {
            // Unreadable now, and so at the next start too: replaced at the first commit.
            order = []
            events = [:]
            holes = 0
            removed = []
            rewrite = true
            log.warn("could not read the queue, starting with it empty: \(error)")
            return
        }
        garbage = records - events.count
        if unreadable > 0 {
            log.warn("skipped \(unreadable) damaged \(unreadable == 1 ? "entry" : "entries") in the queue")
            rewrite = true
        }
    }

    package func add(_ queued: Queued) {
        insert(queued)
        record(Record(add: queued))
    }

    /// Removes the events with these message ids; ids not queued are ignored.
    package func remove<S: Sequence>(_ ids: S) where S.Element == String {
        var removed: [String] = []
        for id in ids where drop(id) { removed.append(id) }
        if removed.isEmpty { return }
        // The removed events' own lines, and the line saying so.
        garbage += removed.count + 1
        if garbage > max(events.count, Self.minGarbage) { rewrite = true } else { record(Record(remove: removed)) }
    }

    package func clear() {
        order = []
        events = [:]
        holes = 0
        removed = []
        rewrite = true
        // An empty log costs nothing to write: tried at once, even on a disk that has been failing, so
        // that what was cleared cannot come back.
        commitsUntilRetry = 0
    }

    /// Forgets what changed since the last commit, without writing it: the engine could not save its
    /// state, and a log written ahead of the state could undo it. The next commit rewrites the log.
    package func discard() {
        pending = ""
        rewrite = true
    }

    /// Writes what changed since the last commit.
    package func commit() {
        if damaged {
            pending = ""
            commitsUntilRetry -= 1
            if commitsUntilRetry > 0 { return }
            rewrite = true
        }
        defer { pending = "" }
        do {
            if rewrite {
                try storage.replaceLog(items().map { "\n" + line(Record(add: $0)) }.joined())
                garbage = 0
            } else if !pending.isEmpty {
                try storage.appendLog(pending)
            } else {
                return
            }
            rewrite = false
            damaged = false
            failures = 0
            warned = false
        } catch {
            damaged = true
            failures += 1
            commitsUntilRetry = failures >= 8 ? Self.retryEvery : 1 << (failures - 1)
            warn("could not save the queue, carrying on in memory: \(error)")
        }
    }

    // — internals —

    private func insert(_ queued: Queued) {
        let id = queued.event.messageId
        if events[id] == nil {
            // An id removed and added again goes to the end, once — not left behind as a hole too.
            if removed.remove(id) != nil {
                order.removeAll { $0 == id }
                holes -= 1
            }
            order.append(id)
        }
        events[id] = queued
    }

    @discardableResult
    private func drop(_ id: String) -> Bool {
        guard events.removeValue(forKey: id) != nil else { return false }
        holes += 1
        removed.insert(id)
        // The order list keeps removed ids until they outnumber the live ones: then it is compacted,
        // so a long run does not grow it without end.
        if holes > max(events.count, 64) {
            order = order.filter { events[$0] != nil }
            holes = 0
            removed = []
        }
        return true
    }

    private func record(_ record: Record) {
        if !rewrite { pending += "\n" + line(record) }
    }

    private func line(_ record: Record) -> String {
        JSONText.string(record.json)
    }

    // A full disk is reported once, not on every event.
    private func warn(_ message: String) {
        if !warned { log.warn(message) }
        warned = true
    }
}
