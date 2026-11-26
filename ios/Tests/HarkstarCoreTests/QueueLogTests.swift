import Foundation
@testable import HarkstarCore
import XCTest

/// The queue on disk: what it costs to add to, and what survives a crash. `QueueLogTest.kt`, in Swift.
final class QueueLogTests: XCTestCase {
    private let properties: [String: JSONValue] = ["sku": .string("X1"), "price": .double(12.5)]

    /// A phone offline long enough to fill the queue: each event costs about its own size, not the queue's.
    func testAFullQueueCostsAboutAnEventPerEvent() throws {
        let storage = CountingStorage()
        let e = try makeEngine(storage)
        for _ in 0 ..< 10000 { _ = e.track("add_to_cart", properties: properties) }
        let eventSize = storage.log.count / 10000
        storage.written = 0
        storage.stateSaves = 0
        for _ in 0 ..< 15000 { _ = e.track("add_to_cart", properties: properties) }
        let perEvent = storage.written / 15000
        // An event added, the oldest's removal noted, and the log rewritten now and then.
        XCTAssertLessThan(perEvent, eventSize * 4, "\(perEvent) characters written per event, for events of \(eventSize)")
        // The state is not rewritten for each event the full queue drops.
        XCTAssertEqual(storage.stateSaves, 0)
        // And the log does not grow without end.
        XCTAssertLessThan(storage.log.count, eventSize * 10000 * 2)
    }

    func testTheQueueSurvivesARestartInOrder() throws {
        let storage = CountingStorage()
        let first = try makeEngine(storage)
        for i in 0 ..< 5 { _ = first.track("e\(i)") }
        _ = try makeEngine(storage).track("e5")
        XCTAssertEqual(reloaded(storage), ["e0", "e1", "e2", "e3", "e4", "e5"])
    }

    func testSentEventsAreGoneAfterARestart() async throws {
        let storage = CountingStorage()
        let first = try makeEngine(storage, transport: SlowServer(delayMillis: 0))
        for i in 0 ..< 150 { _ = first.track("sent_\(i)") }
        await first.flush()
        _ = try makeEngine(storage).track("later")
        XCTAssertEqual(reloaded(storage), ["later"])
    }

    /// A record cut short by a power cut loses that record, and nothing before or after it.
    func testARecordCutShortLosesOnlyItself() throws {
        let storage = CountingStorage()
        let first = try makeEngine(storage)
        for i in 0 ..< 3 { _ = first.track("before_\(i)") }
        storage.log = String(storage.log.dropLast(40))
        let log = KeptLog()
        _ = try makeEngine(storage, log: log).track("after")
        XCTAssertEqual(reloaded(storage), ["before_0", "before_1", "after"])
        XCTAssertTrue(log.warnings.contains { $0.contains("damaged") }, "\(log.warnings)")
    }

    /// A write that fails leaves the log behind the queue, until a later rewrite puts it right.
    func testAFailedWriteIsPutRightLater() throws {
        let storage = CountingStorage()
        let e = try makeEngine(storage)
        _ = e.track("first")
        storage.failNext = 1
        _ = e.track("lost_to_a_full_disk")
        for i in 0 ..< 100 { _ = e.track("later_\(i)") }
        XCTAssertEqual(reloaded(storage), ["first", "lost_to_a_full_disk"] + (0 ..< 100).map { "later_\($0)" })
    }

    /// A full disk is not hit with the whole queue on every event: a rewrite is retried now and then.
    func testAFullDiskIsRetriedNowAndThen() throws {
        let storage = CountingStorage()
        let e = try makeEngine(storage)
        for i in 0 ..< 1000 { _ = e.track("before_\(i)") }
        storage.rewrites = 0
        storage.failNext = .max
        for i in 0 ..< 1000 { _ = e.track("disk_full_\(i)") }
        // After 1, 2, 4 … 64 commits, then every 100.
        XCTAssertLessThanOrEqual(storage.rewrites, 20)
    }

    /// A state that cannot be saved is not undone by a log written ahead of it.
    func testAStateThatCannotBeSavedHoldsTheLogBackToo() throws {
        let storage = CountingStorage()
        let before = try makeEngine(storage)
        _ = before.identify("user_1")
        _ = before.track("purchase")
        let leaving = before.anonymousId
        storage.failState = true
        _ = before.reset()

        // Restarted now: both files as they were before the sign-out, together.
        let restarted = try makeEngine(storage)
        XCTAssertEqual(restarted.userId, "user_1")
        XCTAssertTrue(reloadedItems(storage).allSatisfy { $0.event.anonymousId == leaving },
                      "the sign-out's identify reached the log ahead of the state")

        // The disk recovers in the same run: the next call saves both, signed out.
        storage.failState = false
        _ = before.track("later")
        let after = try makeEngine(storage)
        XCTAssertNil(after.userId)
        XCTAssertNotEqual(after.anonymousId, leaving)
        XCTAssertEqual(reloadedItems(storage).map { $0.event.event ?? $0.event.type }, ["identify", "purchase", "identify", "later"])
    }

    /// What a process killed between the two files leaves: the sign-out's identify is lost, never the
    /// sign-out itself — and what the leaving person did still goes in requests of its own.
    func testKilledBetweenStateAndQueueASignOutStaysSignedOut() async throws {
        let storage = CountingStorage()
        let before = try makeEngine(storage)
        _ = before.identify("user_1")
        _ = before.track("purchase")
        let leaving = before.anonymousId
        // The state is saved and the log's addition is lost, as a process killed between them leaves.
        let logBefore = storage.log
        _ = before.reset()
        storage.log = logBefore

        let after = try makeEngine(storage)
        XCTAssertNil(after.userId, "the person who signed out is back")
        XCTAssertNotEqual(after.anonymousId, leaving)
        _ = after.start()
        let identify = try XCTUnwrap(reloadedItems(storage).last?.event)
        XCTAssertEqual(identify.type, "identify")
        XCTAssertNil(identify.userId)
        XCTAssertEqual(identify.anonymousId, after.anonymousId)

        let server = SlowServer(delayMillis: 0)
        let last = try makeEngine(storage, transport: server)
        await last.flush()
        let theirs = server.requests.filter { $0.contains { $0.user == "user_1" } }
        XCTAssertFalse(theirs.isEmpty)
        for request in theirs { XCTAssertTrue(request.allSatisfy { $0.user == "user_1" }, "\(request)") }
    }

    /// One write that fails, once: the next event's write repairs the log.
    func testAPassingFailureIsRepairedByTheNextEvent() throws {
        let storage = CountingStorage()
        let e = try makeEngine(storage)
        _ = e.track("first")
        storage.failNext = 1
        _ = e.track("lost_for_a_moment")
        _ = e.track("third")
        XCTAssertEqual(reloaded(storage), ["first", "lost_for_a_moment", "third"])
    }

    /// A disk failing for a while: an opt-out is written at once all the same.
    func testAnOptOutIsWrittenAtOnceEvenWhileWritesAreHeldBack() throws {
        let storage = CountingStorage()
        let e = try makeEngine(storage)
        _ = e.track("saved")
        storage.failNext = 5
        for i in 0 ..< 20 { _ = e.track("held_back_\(i)") }
        e.optOut()
        _ = e.optIn()
        _ = e.track("after_opt_in")
        XCTAssertEqual(reloaded(storage), [nil, "after_opt_in"])
    }

    func testOptingBackInDoesNotBringBackWhatAnOptOutCleared() throws {
        let storage = CountingStorage()
        let e = try makeEngine(storage)
        for i in 0 ..< 3 { _ = e.track("before_\(i)") }
        storage.failNext = 1
        e.optOut()
        _ = e.optIn()
        _ = e.track("after_opt_in")
        XCTAssertEqual(reloaded(storage), [nil, "after_opt_in"])
    }

    func testAnOptOutTheDiskRefusedIsClearedAtTheNextStart() throws {
        let storage = CountingStorage()
        let e = try makeEngine(storage)
        for i in 0 ..< 3 { _ = e.track("before_\(i)") }
        storage.failNext = 1
        e.optOut()
        XCTAssertEqual(reloaded(storage), ["before_0", "before_1", "before_2"])
        _ = try makeEngine(storage)
        XCTAssertEqual(reloaded(storage), [])
    }

    func testOnDiskTheSameAsInMemory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("harkstar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let e = try makeEngine(FileStorage(directory: directory), transport: SlowServer(delayMillis: 0))
        for i in 0 ..< 130 { _ = e.track("sent_\(i)") }
        await e.flush()
        _ = e.track("kept_1")
        _ = e.track("kept_2")
        XCTAssertEqual(reloaded(FileStorage(directory: directory)), ["kept_1", "kept_2"])
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), ["state.json", "queue.log"])
        let excluded = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true, "the store must be excluded from backups (contract §10)")
    }
}
