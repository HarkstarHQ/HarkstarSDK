import Foundation

/// A JSON value: an app's properties and traits, carried as they were given.
///
/// Integers stay integers — `12` is sent as `12`, not `12.0` — since the server learns a property's
/// type from what it sees, and a count that arrives as a float is a different property to it.
package enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .double(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    /// An app's value, as JSON. Whatever it is: the library never throws for a property it cannot
    /// represent — a date or an object of the app's own is sent as its description.
    package init(any value: Any?) {
        guard let value else {
            self = .null
            return
        }
        switch value {
        case let value as JSONValue:
            self = value
        case is NSNull:
            self = .null
        // Swift's Bool, integers and floats all arrive as NSNumber; its own type says which it was,
        // where Swift's casts would accept any of them as any of the others.
        case let number as NSNumber:
            self = JSONValue(number: number)
        case let value as String:
            self = .string(value)
        case let value as Substring:
            self = .string(String(value))
        case let value as [String: Any?]:
            self = .object(value.mapValues { JSONValue(any: $0) })
        case let value as [AnyHashable: Any?]:
            self = .object(Dictionary(value.map { (String(describing: $0.key), JSONValue(any: $0.value)) },
                                      uniquingKeysWith: { _, last in last }))
        case let value as [Any?]:
            self = .array(value.map { JSONValue(any: $0) })
        default:
            self = .string(String(describing: value))
        }
    }

    private init(number: NSNumber) {
        // A Bool bridged to NSNumber is the CFBoolean singleton; nothing else is.
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            self = .bool(number.boolValue)
            return
        }
        switch CFNumberGetType(number) {
        case .floatType, .float32Type, .float64Type, .doubleType, .cgFloatType:
            let double = number.doubleValue
            // JSON has no NaN or infinity: written as null, as JavaScript's JSON.stringify does.
            self = double.isFinite ? .double(double) : .null
        default:
            // An unsigned value above Int64's range would wrap to a negative: sent as a float rather
            // than as the wrong number.
            if number.int64Value < 0, number.compare(NSNumber(value: 0)) == .orderedDescending {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.int64Value)
            }
        }
    }

    /// An app's properties or traits.
    package static func object(from map: [String: Any?]) -> [String: JSONValue] {
        map.mapValues { JSONValue(any: $0) }
    }
}
