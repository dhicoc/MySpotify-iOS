import Foundation

enum JSONValue: Decodable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value") }
    }

    subscript(key: String) -> JSONValue? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    var objectValue: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    var stringValue: String? {
        switch self {
        case .string(let value): value
        case .number(let value): String(Int(value))
        default: nil
        }
    }

    var intValue: Int? {
        switch self {
        case .number(let value): Int(value)
        case .string(let value): Int(value)
        default: nil
        }
    }

    var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    var foundationValue: Any {
        switch self {
        case .object(let fields): fields.mapValues(\.foundationValue)
        case .array(let values): values.map(\.foundationValue)
        case .string(let value): value
        case .number(let value): value
        case .bool(let value): value
        case .null: NSNull()
        }
    }

    func firstString(at paths: [[String]]) -> String? {
        for path in paths {
            var current: JSONValue? = self
            for key in path { current = current?[key] }
            if let value = current?.stringValue, !value.isEmpty { return value }
        }
        return nil
    }

    func firstInt(at paths: [[String]]) -> Int? {
        for path in paths {
            var current: JSONValue? = self
            for key in path { current = current?[key] }
            if let value = current?.intValue { return value }
        }
        return nil
    }

    func descendants() -> [JSONValue] {
        switch self {
        case .object(let object): [self] + object.values.flatMap { $0.descendants() }
        case .array(let array): [self] + array.flatMap { $0.descendants() }
        default: [self]
        }
    }
}
