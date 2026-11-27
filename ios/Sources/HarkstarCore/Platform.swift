import Foundation

// What a platform supplies to the library: the network, the disk, the clock, randomness and what the
// device is. The contract's logic is in `Engine` and never touches a platform API directly, which is
// what lets the conformance scenarios drive it on a Mac with a clock they control. The same seams as
// the Kotlin library's `Platform.kt`.

package struct Answer: Sendable {
    package let status: Int?
    package let retryAfterSeconds: Int64?
    package let body: String?

    package init(status: Int?, retryAfterSeconds: Int64?, body: String?) {
        self.status = status
        self.retryAfterSeconds = retryAfterSeconds
        self.body = body
    }

    package static let none = Answer(status: nil, retryAfterSeconds: nil, body: nil)
}

package protocol Transport: Sendable {
    /// Posts `body` — JSON — to `url`, gzip-compressed when `gzip` is set, with the key as a bearer
    /// token. Does not follow redirects. Returns a nil status when no answer arrived within
    /// `timeoutMillis`, or the request could not be made at all. Never throws.
    func post(url: String, apiKey: String, body: Data, gzip: Bool, timeoutMillis: Int64) async -> Answer
}

/// The library's store, somewhere that survives the app being killed and is excluded from backups: a
/// small state, replaced whole when it changes, and the queue's log, added to at the end (see
/// `QueueLog`). Each method may throw; the engine carries on in memory if one does.
/// The store cannot be read yet, though nothing is wrong with it: on iOS, a launch before the phone is
/// first unlocked after a restart, when the system keeps the app's files locked. Thrown instead of an
/// ordinary failure so the library waits rather than starts afresh — which, saved once the phone is
/// unlocked, would replace the person and the queue.
package struct StorageUnavailable: Error, CustomStringConvertible {
    package let underlying: Error
    package init(_ underlying: Error) { self.underlying = underlying }
    package var description: String { "the library's store is locked until the phone is unlocked: \(underlying)" }
}

/// A store whose "locked" answers are taken as ordinary failures — for when the system says the
/// phone's files are not locked, so a file that cannot be read is unreadable for some other reason (a
/// permission, say), and waiting for an unlock would wait for ever. The engine then starts afresh, as
/// for a damaged store, and says so.
package final class LocksAsFailures: Storage {
    private let base: Storage
    package init(_ base: Storage) { self.base = base }

    private func plain<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let error as StorageUnavailable { throw error.underlying }
    }

    package func loadState() throws -> String? { try plain { try base.loadState() } }
    package func saveState(_ value: String) throws { try plain { try base.saveState(value) } }
    package func readLog(_ line: (String) -> Void) throws { try plain { try base.readLog(line) } }
    package func appendLog(_ text: String) throws { try plain { try base.appendLog(text) } }
    package func replaceLog(_ text: String) throws { try plain { try base.replaceLog(text) } }
}

package protocol Storage: AnyObject {
    func loadState() throws -> String?
    /// Replaces the state — all of it, or none of it, whatever happens mid-write.
    func saveState(_ value: String) throws
    /// Hands over the log a line at a time; nothing, if there is none.
    func readLog(_ line: (String) -> Void) throws
    /// Adds to the end of the log.
    func appendLog(_ text: String) throws
    /// Replaces the log — all of it, or none of it, whatever happens mid-write.
    func replaceLog(_ text: String) throws
}

package protocol Clock: Sendable {
    func nowMillis() -> Int64
}

package protocol Ids: Sendable {
    func uuid() -> String
}

/// Between 0 (inclusive) and 1 (exclusive).
package protocol Randomness: Sendable {
    func nextDouble() -> Double
}

package protocol Log: Sendable {
    /// What `debug` asks for: what is sent, and the ordinary course of things.
    func debug(_ message: String)
    /// Something the app's developer needs to know about, whether or not `debug` is on.
    func warn(_ message: String)
}

/// What every event's context says about the device — contract §4.3. Read for each event, so a phone
/// that changes its time zone or language while the app is running reports the new one.
package protocol Device: Sendable {
    var platform: String { get }
    var appVersion: String { get }
    var osVersion: String { get }
    var model: String { get }
    var locale: String { get }
    var timezone: String { get }
}

/// A device whose details never change: the conformance driver's.
package struct FixedDevice: Device {
    package let platform: String
    package let appVersion: String
    package let osVersion: String
    package let model: String
    package let locale: String
    package let timezone: String

    package init(platform: String, appVersion: String, osVersion: String, model: String, locale: String, timezone: String) {
        self.platform = platform
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.model = model
        self.locale = locale
        self.timezone = timezone
    }
}

package struct SystemClock: Clock {
    package init() {}
    package func nowMillis() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
}

package struct RandomIds: Ids {
    package init() {}
    package func uuid() -> String { UUID().uuidString.lowercased() }
}

package struct SystemRandomness: Randomness {
    package init() {}
    package func nextDouble() -> Double { Double.random(in: 0 ..< 1) }
}

/// The time as ISO-8601 in UTC, always with milliseconds, so every timestamp has the same shape:
/// `2026-11-10T08:00:00.000Z`. Computed by hand, as the Kotlin library does, so both write the same
/// text for the same instant whatever the device's calendar or locale.
package func isoTimestamp(_ millis: Int64) -> String {
    let days = floorDiv(millis, 86_400_000)
    let ofDay = millis - days * 86_400_000
    // Days since 1970-01-01 to a civil date: Howard Hinnant's civil_from_days.
    let z = days + 719_468
    let era = floorDiv(z, 146_097)
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let day = doy - (153 * mp + 2) / 5 + 1
    let month = mp < 10 ? mp + 3 : mp - 9
    let year = yoe + era * 400 + (month <= 2 ? 1 : 0)

    let hour = ofDay / 3_600_000
    let minute = ofDay / 60000 % 60
    let second = ofDay / 1000 % 60
    let milli = ofDay % 1000
    return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2)).\(pad(milli, 3))Z"
}

private func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
    let q = a / b
    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
}

private func pad(_ value: Int64, _ width: Int) -> String {
    let text = String(value)
    return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
}

/// Unicode code points: what the server counts a user id's length in.
package func codePointCount(_ text: String) -> Int { text.unicodeScalars.count }

/// User-perceived characters: what the server counts an event name's length in. Swift's own `count`.
package func graphemeCount(_ text: String) -> Int { text.count }
