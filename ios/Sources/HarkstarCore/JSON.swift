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

/// JSON text, written by the library itself rather than `JSONEncoder` — which writes a whole-number
/// float as an integer: `12.0` became `12`. The Kotlin library writes `12.0`, and the server learns a
/// property's type from what it sees, so the same property from the two libraries would arrive as two
/// types. Here a float always keeps its point. Keys are sorted, so the same value always writes the
/// same text; slashes are not escaped, so a deeplink stays readable in the debug log.
package enum JSONText {
    package static func data(_ value: JSONValue) -> Data { Data(string(value).utf8) }

    package static func string(_ value: JSONValue) -> String {
        var out = ""
        write(value, into: &out)
        return out
    }

    private static func write(_ value: JSONValue, into out: inout String) {
        switch value {
        case .null: out += "null"
        case let .bool(b): out += b ? "true" : "false"
        case let .int(i): out += String(i)
        case let .double(d): out += number(d)
        case let .string(s): quote(s, into: &out)
        case let .array(items):
            out += "["
            for (i, item) in items.enumerated() {
                if i > 0 { out += "," }
                write(item, into: &out)
            }
            out += "]"
        case let .object(fields):
            out += "{"
            for (i, key) in fields.keys.sorted().enumerated() {
                if i > 0 { out += "," }
                quote(key, into: &out)
                out += ":"
                write(fields[key]!, into: &out)
            }
            out += "}"
        }
    }

    /// A float as JSON: never NaN or infinite (null instead), and a whole number keeps `.0`.
    private static func number(_ d: Double) -> String {
        guard d.isFinite else { return "null" }
        let text = "\(d)"   // Swift's shortest round-tripping form: "12.0", "12.5", "1e+20"
        return text.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) ? text : text + ".0"
    }

    private static func quote(_ s: String, into out: inout String) {
        out += "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}
