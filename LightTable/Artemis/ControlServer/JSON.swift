import Foundation

/// A plain JSON value, used for tool arguments, schemas and results.
public enum JSON: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public subscript(key: String) -> JSON? { objectValue?[key] }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
                ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements, uniquingKeysWith: { $1 })) }
    public init(nilLiteral: ()) { self = .null }
}

/// Replaces the value of any key that looks like it holds a secret. Applied to every result and every audit entry.
public enum Redactor {
    static let secretKeyFragments = ["password", "passwd", "secret", "token", "apikey", "api_key", "credential", "privatekey", "private_key", "cookie", "authorization"]

    public static func isSecretKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return secretKeyFragments.contains { lowered.contains($0) }
    }

    public static func redact(_ value: JSON) -> JSON {
        switch value {
        case .object(let object):
            return .object(object.reduce(into: [:]) { result, pair in
                result[pair.key] = isSecretKey(pair.key) ? .string("[redacted]") : redact(pair.value)
            })
        case .array(let array):
            return .array(array.map(redact))
        default:
            return value
        }
    }

    /// `redact`, plus every string that holds a URL becomes `[url]`, so links (signed originals links among them)
    /// never sit in the audit trail. Used for audited arguments only, never for what Artemis gets back.
    public static func redactForAudit(_ value: JSON) -> JSON {
        switch redact(value) {
        case .string(let text) where text.contains("://"):
            return .string("[url]")
        case .object(let object):
            return .object(object.mapValues(redactForAudit))
        case .array(let array):
            return .array(array.map(redactForAudit))
        case let other:
            return other
        }
    }
}
