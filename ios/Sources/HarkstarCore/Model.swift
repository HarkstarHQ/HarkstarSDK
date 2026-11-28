import Foundation

// The wire (contract §4), and what the library keeps between launches. Field names on the wire are
// snake_case, as the server requires; the stored state keeps Kotlin's names, so both libraries'
// stores read alike when debugging.

package struct LibraryInfo: Decodable, Equatable, Sendable {
    package let name: String
    package let version: String

    package init(name: String, version: String) {
        self.name = name
        self.version = version
    }
}

/// Every event carries all of it but `campaignId` and `pushToken` — except the unlink sent by a
/// `reset()` while opted out, which carries only the library and the push token (contract §10).
package struct EventContext: Decodable, Equatable, Sendable {
    package var platform: String?
    package var library: LibraryInfo
    package var appVersion: String?
    package var osVersion: String?
    package var deviceModel: String?
    package var locale: String?
    package var timezone: String?
    package var sessionId: String?
    package var campaignId: String?
    package var pushToken: String?

    enum CodingKeys: String, CodingKey {
        case platform, library, locale, timezone
        case appVersion = "app_version"
        case osVersion = "os_version"
        case deviceModel = "device_model"
        case sessionId = "session_id"
        case campaignId = "campaign_id"
        case pushToken = "push_token"
    }
}

package struct Event: Decodable, Equatable, Sendable {
    package var type: String
    package var event: String?
    package var messageId: String
    package var timestamp: String
    package var anonymousId: String
    package var userId: String?
    package var userHash: String?
    package var properties: [String: JSONValue]?
    package var traits: [String: JSONValue]?
    package var context: EventContext

    enum CodingKeys: String, CodingKey {
        case type, event, timestamp, properties, traits, context
        case messageId = "message_id"
        case anonymousId = "anonymous_id"
        case userId = "user_id"
        case userHash = "user_hash"
    }
}

/// An event, and when the call that made it happened — kept so the 7-day rule needs no date parsing.
package struct Queued: Decodable, Equatable, Sendable {
    package var at: Int64
    package var event: Event
}

package struct Batch: Decodable, Sendable {
    package var batch: [Event]
}

package struct State: Decodable, Equatable, Sendable {
    package var anonymousId: String
    package var sessionId: String?
    package var userId: String?
    package var userHash: String?
    package var pushToken: String?
    package var campaignId: String?
    package var backgroundAt: Int64?
    /// The person's choice, once made: out (`optedOut`) or in (`optedIn`). Neither, and
    /// `startOptedOut` decides.
    package var optedOut: Bool = false
    package var optedIn: Bool = false
    package var recentOpens: [String] = []
    /// Events that start a request of their own: none before them goes in it (contract §9).
    package var requestStarts: [String] = []
    /// A signed-in identify has been queued since the last `reset()`: the server may have this device
    /// linked to someone, so a `reset()` while opted out has someone to unlink (contract §10).
    package var linked: Bool = false
    /// The unlink a `reset()` while opted out sends — the one thing sent while opted out — until the
    /// server confirms it or `optIn()` supersedes it. Kept here, not in the queue, which opted out is
    /// always empty.
    package var pendingUnlink: Queued?
    /// The message id of a sign-out's identify queued from a device the server may have as the leaving
    /// person's: if `optOut()` discards it undelivered, an unlink is held in its place.
    package var queuedSignOut: String?

    package init(anonymousId: String) {
        self.anonymousId = anonymousId
    }

    enum CodingKeys: String, CodingKey {
        case anonymousId, sessionId, userId, userHash, pushToken, campaignId, backgroundAt, optedOut, optedIn, recentOpens, requestStarts
        case linked, pendingUnlink, queuedSignOut
    }

    // Absent fields take their defaults, so a store written by an older version still reads.
    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        anonymousId = try c.decode(String.self, forKey: .anonymousId)
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        userId = try c.decodeIfPresent(String.self, forKey: .userId)
        userHash = try c.decodeIfPresent(String.self, forKey: .userHash)
        pushToken = try c.decodeIfPresent(String.self, forKey: .pushToken)
        campaignId = try c.decodeIfPresent(String.self, forKey: .campaignId)
        backgroundAt = try c.decodeIfPresent(Int64.self, forKey: .backgroundAt)
        optedOut = try c.decodeIfPresent(Bool.self, forKey: .optedOut) ?? false
        optedIn = try c.decodeIfPresent(Bool.self, forKey: .optedIn) ?? false
        recentOpens = try c.decodeIfPresent([String].self, forKey: .recentOpens) ?? []
        requestStarts = try c.decodeIfPresent([String].self, forKey: .requestStarts) ?? []
        linked = try c.decodeIfPresent(Bool.self, forKey: .linked) ?? false
        pendingUnlink = try c.decodeIfPresent(Queued.self, forKey: .pendingUnlink)
        queuedSignOut = try c.decodeIfPresent(String.self, forKey: .queuedSignOut)
    }
}

// — as JSON, for `JSONText`: snake_case on the wire, the stored state in Kotlin's names, and an absent
// optional left out rather than written as null. —

package protocol JSONRepresentable {
    var json: JSONValue { get }
}

extension JSONRepresentable {
    /// The value as JSON text, as bytes.
    package var jsonData: Data { JSONText.data(json) }
}

private func fields(_ pairs: [(String, JSONValue?)]) -> JSONValue {
    .object(Dictionary(pairs.compactMap { key, value in value.map { (key, $0) } }, uniquingKeysWith: { a, _ in a }))
}

private func text(_ value: String?) -> JSONValue? { value.map(JSONValue.string) }

extension LibraryInfo: JSONRepresentable {
    package var json: JSONValue { fields([("name", .string(name)), ("version", .string(version))]) }
}

extension EventContext: JSONRepresentable {
    package var json: JSONValue {
        fields([
            ("platform", text(platform)),
            ("library", library.json),
            ("app_version", text(appVersion)),
            ("os_version", text(osVersion)),
            ("device_model", text(deviceModel)),
            ("locale", text(locale)),
            ("timezone", text(timezone)),
            ("session_id", text(sessionId)),
            ("campaign_id", text(campaignId)),
            ("push_token", text(pushToken)),
        ])
    }
}

extension Event: JSONRepresentable {
    package var json: JSONValue {
        fields([
            ("type", .string(type)),
            ("event", text(event)),
            ("message_id", .string(messageId)),
            ("timestamp", .string(timestamp)),
            ("anonymous_id", .string(anonymousId)),
            ("user_id", text(userId)),
            ("user_hash", text(userHash)),
            ("properties", properties.map(JSONValue.object)),
            ("traits", traits.map(JSONValue.object)),
            ("context", context.json),
        ])
    }
}

extension Queued: JSONRepresentable {
    package var json: JSONValue { fields([("at", .int(at)), ("event", event.json)]) }
}

extension Batch: JSONRepresentable {
    package var json: JSONValue { fields([("batch", .array(batch.map(\.json)))]) }
}

extension State: JSONRepresentable {
    package var json: JSONValue {
        fields([
            ("anonymousId", .string(anonymousId)),
            ("sessionId", text(sessionId)),
            ("userId", text(userId)),
            ("userHash", text(userHash)),
            ("pushToken", text(pushToken)),
            ("campaignId", text(campaignId)),
            ("backgroundAt", backgroundAt.map(JSONValue.int)),
            ("optedOut", .bool(optedOut)),
            ("optedIn", .bool(optedIn)),
            ("recentOpens", .array(recentOpens.map(JSONValue.string))),
            ("requestStarts", .array(requestStarts.map(JSONValue.string))),
            ("linked", .bool(linked)),
            ("pendingUnlink", pendingUnlink?.json),
            ("queuedSignOut", text(queuedSignOut)),
        ])
    }
}

// — read back from JSON —
//
// Queued events are read with JSONSerialization, not JSONDecoder: JSONDecoder reads `12.0` as the
// integer 12, so a float the app sent would come back from the queue as an integer after a restart.
// JSONSerialization keeps whether a number had a point, and `JSONValue(any:)` keeps that.

extension LibraryInfo {
    init?(json: Any?) {
        guard let o = json as? [String: Any], let name = o["name"] as? String, let version = o["version"] as? String else { return nil }
        self.init(name: name, version: version)
    }
}

extension EventContext {
    init?(json: Any?) {
        guard let o = json as? [String: Any], let library = LibraryInfo(json: o["library"]),
              let platform = o["platform"] as? String, let sessionId = o["session_id"] as? String else { return nil }
        self.init(platform: platform, library: library, appVersion: o["app_version"] as? String,
                  osVersion: o["os_version"] as? String, deviceModel: o["device_model"] as? String,
                  locale: o["locale"] as? String, timezone: o["timezone"] as? String, sessionId: sessionId,
                  campaignId: o["campaign_id"] as? String, pushToken: o["push_token"] as? String)
    }
}

extension Event {
    init?(json: Any?) {
        guard let o = json as? [String: Any], let type = o["type"] as? String, let messageId = o["message_id"] as? String,
              let timestamp = o["timestamp"] as? String, let anonymousId = o["anonymous_id"] as? String,
              let context = EventContext(json: o["context"]) else { return nil }
        func object(_ key: String) -> [String: JSONValue]? {
            (o[key] as? [String: Any]).map { $0.mapValues { JSONValue(any: $0) } }
        }
        self.init(type: type, event: o["event"] as? String, messageId: messageId, timestamp: timestamp, anonymousId: anonymousId,
                  userId: o["user_id"] as? String, userHash: o["user_hash"] as? String, properties: object("properties"),
                  traits: object("traits"), context: context)
    }
}

extension Queued {
    init?(json: Any?) {
        guard let o = json as? [String: Any], let at = (o["at"] as? NSNumber)?.int64Value, let event = Event(json: o["event"]) else { return nil }
        self.init(at: at, event: event)
    }
}
