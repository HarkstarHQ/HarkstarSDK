import Foundation

// The wire (contract §4), and what the library keeps between launches. Field names on the wire are
// snake_case, as the server requires; the stored state keeps Kotlin's names, so both libraries'
// stores read alike when debugging.

package struct LibraryInfo: Codable, Equatable, Sendable {
    package let name: String
    package let version: String

    package init(name: String, version: String) {
        self.name = name
        self.version = version
    }
}

package struct EventContext: Codable, Equatable, Sendable {
    package var platform: String
    package var library: LibraryInfo
    package var appVersion: String
    package var osVersion: String
    package var deviceModel: String
    package var locale: String
    package var timezone: String
    package var sessionId: String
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

package struct Event: Codable, Equatable, Sendable {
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
package struct Queued: Codable, Equatable, Sendable {
    package var at: Int64
    package var event: Event
}

package struct Batch: Codable, Sendable {
    package var batch: [Event]
}

package struct State: Codable, Equatable, Sendable {
    package var anonymousId: String
    package var sessionId: String?
    package var userId: String?
    package var userHash: String?
    package var pushToken: String?
    package var campaignId: String?
    package var backgroundAt: Int64?
    package var optedOut: Bool = false
    package var recentOpens: [String] = []
    /// Events that start a request of their own: none before them goes in it (contract §9).
    package var requestStarts: [String] = []

    package init(anonymousId: String) {
        self.anonymousId = anonymousId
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
        recentOpens = try c.decodeIfPresent([String].self, forKey: .recentOpens) ?? []
        requestStarts = try c.decodeIfPresent([String].self, forKey: .requestStarts) ?? []
    }
}

/// The library's JSON: no escaped slashes (a deeplink stays readable in the debug log), keys sorted
/// so the same state always writes the same text — the engine compares texts to skip a rewrite.
package enum Coding {
    package static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
