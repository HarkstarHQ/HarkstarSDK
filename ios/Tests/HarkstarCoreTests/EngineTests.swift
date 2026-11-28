import Foundation
@testable import HarkstarCore
import XCTest

/// The engine's guarantees the scenarios cannot reach — `EngineTest.kt`, in Swift — and the transport.
final class EngineTests: XCTestCase {
    /// Calls made the way the facade makes them: each at once, its flush set going without waiting.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var flushes: [Task<Void, Never>] = []
        let engine: Engine
        init(_ engine: Engine) { self.engine = engine }

        func run(_ call: (Engine) -> Bool) {
            if call(engine) {
                let engine = self.engine
                let task = Task { _ = await engine.flush() }
                lock.lock()
                flushes.append(task)
                lock.unlock()
            }
        }

        private func pending() -> [Task<Void, Never>] {
            lock.lock()
            defer { lock.unlock() }
            return flushes
        }

        func settle() async {
            for task in pending() { await task.value }
            await engine.flush()
        }
    }

    /// With each flush waiting on the network, a call made after `reset()` must not run against the
    /// state from before it.
    func testACallAfterResetSeesThePersonGone() async throws {
        let server = SlowServer()
        let calls = Calls(try makeEngine(CountingStorage(), transport: server))
        calls.run { $0.identify("alice") }
        calls.run { $0.track("alice_event") }
        calls.run { $0.reset() }
        calls.run { $0.track("after_reset") }
        calls.run { $0.identify("bob") }
        calls.run { $0.track("bob_purchase") }
        await calls.settle()

        let byName = Dictionary(server.events.filter { $0.name != "identify" }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byName["alice_event"]?.user, "alice")
        XCTAssertNil(byName["after_reset"]?.user)
        XCTAssertEqual(byName["bob_purchase"]?.user, "bob")
        // Alice's id, then the one reset made — which Bob signs in on. No second reset for Bob.
        XCTAssertEqual(Set(server.events.compactMap(\.anonymous)).count, 2, "\(server.events)")
        XCTAssertEqual(byName["after_reset"]?.anonymous, byName["bob_purchase"]?.anonymous)
    }

    /// Contract §9: whichever flush sends them, the leaving person's events go in requests of their own.
    func testTheLeavingPersonsEventsGoInRequestsOfTheirOwnEvenMidFlush() async throws {
        let server = SlowServer()
        let calls = Calls(try makeEngine(CountingStorage(), transport: server))
        calls.run { $0.identify("alice") } // its flush is still out while the rest happens
        calls.run { $0.track("alice_1") }
        calls.run { $0.track("alice_2") }
        calls.run { $0.reset() }
        calls.run { $0.track("anonymous_1") }
        calls.run { $0.identify("bob") }
        calls.run { $0.track("bob_1") }
        await calls.settle()

        XCTAssertTrue(server.events.contains { $0.name == "bob_1" })
        let alices = server.requests.filter { $0.contains { $0.user == "alice" } }
        XCTAssertFalse(alices.isEmpty)
        for request in alices { XCTAssertTrue(request.allSatisfy { $0.user == "alice" }, "\(request)") }
    }

    func testANumberJSONCannotHoldIsSentAsNull() async throws {
        let server = SlowServer(delayMillis: 0)
        let e = try makeEngine(CountingStorage(), transport: server)
        _ = e.track("ratio", properties: JSONValue.object(from: ["nan": Double.nan, "inf": Float.infinity, "ok": 1.5, "n": 3, "yes": true]))
        await e.flush()
        let props = try XCTUnwrap(server.events.first { $0.name == "ratio" }?.json["properties"] as? [String: Any])
        XCTAssertTrue(props["nan"] is NSNull)
        XCTAssertTrue(props["inf"] is NSNull)
        XCTAssertEqual(props["ok"] as? Double, 1.5)
        // Integers stay integers, and a Bool is not a number.
        XCTAssertEqual((props["n"] as? NSNumber).map { CFNumberIsFloatType($0) }, false)
        XCTAssertEqual(props["yes"] as? Bool, true)
        XCTAssertEqual((props["yes"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() }, true)
    }

    func testAFullDiskIsLoggedOnceAndEventsAreStillSent() async throws {
        let server = SlowServer(delayMillis: 0)
        let log = KeptLog()
        let storage = CountingStorage()
        storage.failState = true
        storage.failNext = .max
        let e = try makeEngine(storage, transport: server, log: log)
        for i in 0 ..< 3 { _ = e.track("offline_\(i)") }
        await e.flush()
        XCTAssertEqual(server.events.map(\.name), ["offline_0", "offline_1", "offline_2"])
        // Once, not once per event.
        XCTAssertEqual(log.warnings.filter { $0.contains("could not save") }.count, 1, "\(log.warnings)")
    }

    /// An app that switches startOptedOut on in an update, for someone who never chose: what the last
    /// version queued is discarded unsent, and nothing new is queued, until optIn.
    func testSwitchingStartOptedOutOnDiscardsWhatWasQueued() async throws {
        let disk = CountingStorage()
        let before = try makeEngine(disk)
        _ = before.start()
        _ = before.track("queued_offline")
        let server = SlowServer(delayMillis: 0)
        let out = try makeEngine(disk, transport: server, startOptedOut: true)
        XCTAssertFalse(out.start())
        _ = out.track("while_out")
        await out.flush()
        XCTAssertEqual(server.events.map(\.name), [])
        let opted = try makeEngine(disk, transport: server, startOptedOut: true)
        _ = opted.start()
        XCTAssertTrue(opted.optIn())
        _ = opted.track("after")
        await opted.flush()
        XCTAssertEqual(server.events.map(\.name), ["identify", "after"])
    }

    /// The choice is written to the store, read back, and wins over the setting at the next launch.
    func testAChoiceIsSavedAndReadBack() throws {
        let disk = CountingStorage()
        let first = try makeEngine(disk, startOptedOut: true)
        _ = first.optIn()
        XCTAssertTrue(try makeEngine(disk, startOptedOut: true).start())
        let second = try makeEngine(disk)
        second.optOut()
        XCTAssertFalse(try makeEngine(disk).start())
    }

    /// A store saved before choices were recorded as in or out: an opt-out in it still holds.
    func testAnOptOutSavedBeforeOptedInExistedStillHolds() async throws {
        let server = SlowServer(delayMillis: 0)
        let e = try makeEngine(CountingStorage(state: #"{"anonymousId": "a", "optedOut": true}"#), transport: server)
        XCTAssertFalse(e.start())
        _ = e.track("while_out")
        await e.flush()
        XCTAssertEqual(server.events.map(\.name), [])
    }

    func testAnUnreadableStoreStartsAfreshAndSaysSo() throws {
        let log = KeptLog()
        let broken = try makeEngine(CountingStorage(state: #"{"anonymousId": "a", "sessionId": [tru"#), log: log)
        XCTAssertFalse(broken.anonymousId.isEmpty)
        XCTAssertTrue(log.warnings.contains { $0.contains("starting afresh") }, "\(log.warnings)")

        let failing = CountingStorage()
        failing.failLoad = true
        XCTAssertFalse(try makeEngine(failing).anonymousId.isEmpty)
    }

    func testASecretKeyIsRefused() {
        XCTAssertThrowsError(try Engine(
            config: Configuration(apiKey: " sk_live_x"), device: FixedDevice(platform: "ios", appVersion: "", osVersion: "", model: "", locale: "", timezone: ""),
            library: LibraryInfo(name: "t", version: "0"), transport: Offline(), storage: CountingStorage(),
            clock: SystemClock(), ids: RandomIds(), random: FixedRandomness(), log: KeptLog()
        )) { XCTAssertTrue($0 is SecretKeyError) }
    }

    func testTimestampsMatchFoundation() {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.calendar = Calendar(identifier: .iso8601)
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        var generator = SystemRandomNumberGenerator()
        let samples: [Int64] = [0, -1, 951_782_400_000, 1_794_297_600_000, 4_107_542_399_999]
            + (0 ..< 20000).map { _ in Int64.random(in: -2_208_988_800_000 ..< 4_102_444_800_000, using: &generator) }
        for millis in samples {
            let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
            XCTAssertEqual(isoTimestamp(millis), format.string(from: date), "at \(millis)")
        }
    }

    func testGzipIsWhatGunzipReads() throws {
        let body = Data(String(repeating: #"{"event":"add_to_cart","properties":{"sku":"X1"}}"#, count: 50).utf8)
        let compressed = try XCTUnwrap(Gzip.compress(body))
        XCTAssertLessThan(compressed.count, body.count / 4)
        XCTAssertEqual(try runNode(#"process.stdout.write(require("zlib").gunzipSync(require("fs").readFileSync(0)).toString("hex"))"#, input: compressed),
                       body.map { String(format: "%02x", $0) }.joined())
    }

    // — the transport —

    func testAKeyThatCannotBeAHeaderIsNoAnswerNotACrash() async {
        let answer = await URLSessionTransport().post(url: "http://127.0.0.1:9/v1/ingest", apiKey: "pk_live\nx",
                                                      body: Data("{}".utf8), gzip: false, timeoutMillis: 1000)
        XCTAssertNil(answer.status)
    }

    func testAServerThatNeverAnswersIsNoAnswerWithinTheTimeout() async throws {
        let server = try NodeServer(#"require("net").createServer(() => {}).listen(0, "127.0.0.1", function () { console.log(this.address().port) })"#)
        defer { server.stop() }
        let started = Date()
        let answer = await URLSessionTransport().post(url: "http://127.0.0.1:\(server.port)/v1/ingest", apiKey: "pk_live_x",
                                                      body: Data("{}".utf8), gzip: false, timeoutMillis: 500)
        XCTAssertNil(answer.status)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testARedirectIsNotFollowed() async throws {
        let server = try NodeServer(#"require("http").createServer((q, s) => { s.writeHead(q.url === "/v1/ingest" ? 302 : 202, { location: "/elsewhere" }); s.end("{}") }).listen(0, "127.0.0.1", function () { console.log(this.address().port) })"#)
        defer { server.stop() }
        let answer = await URLSessionTransport().post(url: "http://127.0.0.1:\(server.port)/v1/ingest", apiKey: "pk_live_x",
                                                      body: Data("{}".utf8), gzip: false, timeoutMillis: 5000)
        XCTAssertEqual(answer.status, 302)
    }

    func testRetryAfterAsAnHTTPDate() async throws {
        let server = try NodeServer(#"require("http").createServer((q, s) => { s.writeHead(503, { "retry-after": "Tue, 10 Nov 2026 08:02:00 GMT" }); s.end() }).listen(0, "127.0.0.1", function () { console.log(this.address().port) })"#)
        defer { server.stop() }
        let now: Int64 = 1_794_297_600_000
        let answer = await URLSessionTransport(now: { now }).post(url: "http://127.0.0.1:\(server.port)/v1/ingest", apiKey: "pk_live_x",
                                                                  body: Data("{}".utf8), gzip: false, timeoutMillis: 5000)
        XCTAssertEqual(answer.status, 503)
        XCTAssertEqual(answer.retryAfterSeconds, 120)
    }
}

/// A throwaway server written in Node, which the conformance tests need anyway.
private final class NodeServer {
    let process = Process()
    let port: Int

    init(_ script: String) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", "-e", script]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        var line = Data()
        while true {
            let byte = out.fileHandleForReading.readData(ofLength: 1)
            if byte.isEmpty || byte == Data([0x0A]) { break }
            line.append(byte)
        }
        port = Int(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)) ?? 0
    }

    func stop() { process.terminate() }
}

private func runNode(_ script: String, input: Data) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["node", "-e", script]
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    try process.run()
    stdin.fileHandleForWriting.write(input)
    try stdin.fileHandleForWriting.close()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: output, as: UTF8.self)
}

/// The first review's findings in the core, each with the test that would have caught it.
final class ReviewFixTests: XCTestCase {
    /// Answers every request as told.
    private struct Answering: Transport {
        let answer: Answer
        func post(url: String, apiKey: String, body: Data, gzip: Bool, timeoutMillis: Int64) async -> Answer { answer }
    }

    /// A header is whatever a server or a proxy sends: Retry-After near Int64's limit used to trap.
    func testAHugeRetryAfterIsCappedNotACrash() async throws {
        let e = try makeEngine(CountingStorage(), transport: Answering(answer: Answer(status: 429, retryAfterSeconds: .max, body: nil)))
        _ = e.track("a")
        await e.flush()
        XCTAssertFalse(e.tick(), "an hour's wait at most, not now")
    }

    /// Settings an app passes are capped before they are multiplied.
    func testHugeSettingsAreNotACrash() async throws {
        let e = try Engine(
            config: Configuration(apiKey: "pk_live_x", endpoint: "http://unused", flushIntervalSeconds: .max, requestTimeoutSeconds: .max),
            device: FixedDevice(platform: "ios", appVersion: "", osVersion: "", model: "", locale: "", timezone: ""),
            library: LibraryInfo(name: "t", version: "0"), transport: Offline(), storage: CountingStorage(),
            clock: SystemClock(), ids: RandomIds(), random: FixedRandomness(), log: KeptLog()
        )
        _ = e.track("a")
        _ = e.tick()
        await e.flush()
    }

    /// A whole-number float stays a float, as the Kotlin library sends it — sent, and read back from
    /// the queue after a restart.
    func testAWholeFloatIsSentAsAFloat() async throws {
        let storage = CountingStorage()
        let first = try makeEngine(storage)
        _ = first.track("price", properties: JSONValue.object(from: ["whole": 12.0, "half": 12.5, "count": 12, "big": 1e20]))
        let server = SlowServer(delayMillis: 0)
        let restarted = try makeEngine(storage, transport: server)
        await restarted.flush()
        let raw = try XCTUnwrap(server.requests.first.flatMap { _ in server.lastBody })
        XCTAssertTrue(raw.contains(#""whole":12.0"#), raw)
        XCTAssertTrue(raw.contains(#""half":12.5"#), raw)
        XCTAssertTrue(raw.contains(#""count":12,"#) || raw.contains(#""count":12}"#), raw)
        XCTAssertTrue(raw.contains(#""big":1e+20"#), raw)
    }

    /// What the library writes is JSON any parser reads back the same, whatever the text holds.
    func testWrittenJSONReadsBackTheSame() throws {
        let value = JSONValue.object([
            "text": .string("quote \" backslash \\ slash / line\nbreak tab\t bell \u{07} emoji 🇧🇩 বাংলা"),
            "nested": .array([.int(-3), .double(-0.5), .bool(false), .null]),
        ])
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONText.data(value)) as? [String: Any])
        XCTAssertEqual(JSONValue(any: parsed), value)
        XCTAssertTrue(JSONText.string(value).contains("slash /"), "slashes are not escaped")
    }

    /// A store locked until the phone is unlocked is not mistaken for a damaged one.
    func testALockedStoreStopsTheStartRatherThanStartingAfresh() throws {
        let locked = LockedStorage()
        locked.state = #"{"anonymousId":"kept","userId":"alice"}"#
        XCTAssertThrowsError(try makeEngine(locked)) { XCTAssertTrue($0 is StorageUnavailable) }
        XCTAssertEqual(locked.state, #"{"anonymousId":"kept","userId":"alice"}"#, "nothing written over the person")

        locked.unlocked = true
        XCTAssertEqual(try makeEngine(locked).userId, "alice")
    }

    /// When the system says the phone's files are not locked, a store answering "locked" is broken
    /// for another reason — a file's permissions, say — and the engine starts afresh rather than wait
    /// for ever. A real file with no permissions gives the same error a locked one does.
    func testAStoreLockedForAnotherReasonStartsAfresh() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("harkstar-\(UUID().uuidString)")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: directory.appendingPathComponent("state.json").path)
            try? FileManager.default.removeItem(at: directory)
        }
        let first = try makeEngine(FileStorage(directory: directory))
        _ = first.identify("alice")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: directory.appendingPathComponent("state.json").path)

        XCTAssertThrowsError(try makeEngine(FileStorage(directory: directory))) { XCTAssertTrue($0 is StorageUnavailable, "\($0)") }
        let log = KeptLog()
        let afresh = try makeEngine(LocksAsFailures(FileStorage(directory: directory)), log: log)
        XCTAssertNil(afresh.userId)
        XCTAssertTrue(log.warnings.contains { $0.contains("starting afresh") }, "\(log.warnings)")
    }

    /// Times read back from a damaged store, at Int64's very edge, do not trap.
    func testStoredTimesAtTheEdgeDoNotTrap() async throws {
        let storage = CountingStorage(state: #"{"anonymousId":"a","sessionId":"s","campaignId":"c","backgroundAt":-9223372036854775808}"#)
        storage.log = "\n" + #"{"add":{"at":-9223372036854775808,"event":{"type":"track","event":"old","message_id":"m1","timestamp":"2026-01-01T00:00:00.000Z","anonymous_id":"a","context":{"platform":"ios","library":{"name":"t","version":"0"},"session_id":"s"}}}}"#
        let e = try makeEngine(storage, transport: SlowServer(delayMillis: 0))
        _ = e.start()
        _ = e.foreground()
        _ = e.track("now")
        _ = e.handleNotificationOpened(["campaign_id": "cmp"], messageId: "x")
        await e.flush()
    }

    func testDataProtectionErrorsReadAsLocked() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        XCTAssertTrue(FileStorage.locked(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))
        XCTAssertTrue(FileStorage.locked(NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSUnderlyingErrorKey: posix])))
        XCTAssertFalse(FileStorage.locked(NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError)))
    }

    /// An id removed and queued again is queued once, at the end — as Kotlin's LinkedHashMap keeps it.
    func testAnIdQueuedAgainIsQueuedOnce() throws {
        let log = QueueLog(storage: CountingStorage(), log: KeptLog())
        let e = try makeEngine(CountingStorage())
        _ = e
        func queued(_ id: String) -> Queued {
            Queued(at: 0, event: Event(type: "track", event: id, messageId: id, timestamp: isoTimestamp(0), anonymousId: "a",
                                       context: EventContext(platform: "ios", library: LibraryInfo(name: "t", version: "0"), appVersion: "",
                                                             osVersion: "", deviceModel: "", locale: "", timezone: "", sessionId: "s")))
        }
        log.add(queued("a"))
        log.add(queued("b"))
        log.remove(["a"])
        log.add(queued("a"))
        XCTAssertEqual(log.items().map(\.event.messageId), ["b", "a"])
        XCTAssertEqual(log.oldest(5), ["b", "a"])
    }

    /// A long queue on disk reads back whole, across the reader's chunks.
    func testALongLogOnDiskReadsBackWhole() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("harkstar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let e = try makeEngine(FileStorage(directory: directory))
        for i in 0 ..< 2000 { _ = e.track("e\(i)", properties: ["padding": .string(String(repeating: "x", count: 100))]) }
        XCTAssertEqual(reloaded(FileStorage(directory: directory)), (0 ..< 2000).map { "e\($0)" })
    }
}

/// A store the system has locked until it is told otherwise.
final class LockedStorage: CountingStorage, @unchecked Sendable {
    var unlocked = false
    override func loadState() throws -> String? {
        if !unlocked { throw StorageUnavailable(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)) }
        return try super.loadState()
    }
    override func readLog(_ line: (String) -> Void) throws {
        if !unlocked { throw StorageUnavailable(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)) }
        try super.readLog(line)
    }
}
