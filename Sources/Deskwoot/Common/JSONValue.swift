import Foundation

/// A JSON value as the widget API sends it.
///
/// The API grows new fields over time, so every answer is read field by
/// field from this tree instead of strict `Decodable` models: an unknown
/// field is ignored and a missing one falls back to the default the web
/// widget uses. Raw values are also what the disk cache keeps, so a field
/// this SDK version does not know yet survives a cache round trip.
enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

// MARK: - Reading

extension JSONValue {
    subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// A string with text in it, trimmed; nil for anything else (the web
    /// widget's `typeof v === "string" && v.trim()` check).
    var text: String? {
        guard case .string(let value) = self else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// True only for a JSON `true`, as the web widget's `=== true` reads it.
    var isTrue: Bool { boolValue == true }

    var doubleValue: Double? {
        if case .number(let value) = self, value.isFinite { return value }
        return nil
    }

    /// A finite number rounded down to an integer.
    var intValue: Int? {
        guard let value = doubleValue, abs(value) < 9_007_199_254_740_992 else { return nil }
        return Int(value.rounded(.down))
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// This value when `condition` holds, else no value. (A bare `nil` in a
    /// ternary would become JSON null: the type takes nil literals.)
    func kept(if condition: Bool) -> JSONValue? {
        condition ? self : Optional<JSONValue>.none
    }

    /// This value when it is an object, else no value.
    var asObject: JSONValue? { kept(if: objectValue != nil) }
}

// MARK: - Coding

extension JSONValue: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            // Whole numbers go out as integers: the CSAT route stores the
            // rating in an integer column (spec A1.9).
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    /// The deepest nesting accepted. The decoder recurses once per level;
    /// on a 512 KB thread stack a few hundred levels crash the host app,
    /// and no widget API answer comes near this.
    static let maxDepth = 64

    /// Larger texts are refused before parsing.
    static let maxBytes = 16 << 20

    /// More values than this are refused before parsing: a small text of
    /// millions of tiny values would take far more memory decoded. No
    /// widget API answer comes near it (a poll of 300 rows has about 10,000).
    static let maxValues = 250_000

    /// Parses JSON text; nil for anything that is not JSON, nests deeper
    /// than `maxDepth`, holds more than `maxValues` values or is larger
    /// than `maxBytes`.
    static func parse(_ data: Data) -> JSONValue? {
        guard !data.isEmpty, data.count <= maxBytes else { return nil }
        let shape = shape(of: data)
        guard shape.depth <= maxDepth, shape.values <= maxValues else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// The deepest `[`/`{` nesting outside strings, by one pass over the
    /// bytes (no recursion).
    static func nestingDepth(of data: Data) -> Int {
        shape(of: data).depth
    }

    /// The deepest nesting and about how many values the text holds (every
    /// comma and every opened container, outside strings), in one pass;
    /// it stops counting once a limit is passed.
    static func shape(of data: Data) -> (depth: Int, values: Int) {
        var depth = 0
        var deepest = 0
        var values = 1
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
                continue
            }
            switch byte {
            case 0x22:
                inString = true
            case 0x5B, 0x7B:
                depth += 1
                values += 1
                if depth > deepest {
                    deepest = depth
                    if deepest > maxDepth { return (deepest, values) }
                }
            case 0x5D, 0x7D:
                depth -= 1
            case 0x2C:
                values += 1
                if values > maxValues { return (deepest, values) }
            default:
                break
            }
        }
        return (deepest, values)
    }

    /// The value as compact JSON text with sorted keys (stable for caches
    /// and tests).
    func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)) ?? Data("null".utf8)
    }
}

// MARK: - Building

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(nilLiteral: ()) { self = .null }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        var object: [String: JSONValue] = [:]
        for (key, value) in elements { object[key] = value }
        self = .object(object)
    }

    /// A string, or JSON null for nil.
    static func optional(_ value: String?) -> JSONValue {
        value.map(JSONValue.string) ?? .null
    }

    /// An ISO 8601 date the way the server writes them, or JSON null.
    static func date(_ value: Date?) -> JSONValue {
        value.map { .string(ISODate.format($0)) } ?? .null
    }
}
