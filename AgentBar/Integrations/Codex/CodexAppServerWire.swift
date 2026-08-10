import Foundation

/// Minimal JSON value used at the app-server boundary. Keeping the wire dynamic
/// lets AgentBar tolerate fields added by newer Codex builds while decoding the
/// small, version-pinned result shapes it actually uses.
enum CodexJSONValue: Hashable, Sendable, Codable {
    case object([String: CodexJSONValue])
    case array([CodexJSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .number(Double(value))
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([CodexJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: CodexJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported Codex JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var integerValue: Int? {
        guard case .number(let number) = self, number.rounded() == number else { return nil }
        return Int(exactly: number)
    }
}

struct CodexRPCErrorPayload: Decodable, Hashable, Sendable {
    let code: Int
    let message: String
}

struct CodexRPCMessage: Decodable, Hashable, Sendable {
    let id: CodexJSONValue?
    let result: CodexJSONValue?
    let error: CodexRPCErrorPayload?
    let method: String?
    let params: CodexJSONValue?
}

struct CodexRPCRequest: Encodable, Sendable {
    let method: String
    let id: Int
    let params: CodexJSONValue?
}

struct CodexRPCNotification: Encodable, Sendable {
    let method: String
    let params: CodexJSONValue?
}

enum CodexWireCodec {
    private static let decoder = JSONDecoder()
    private static let encoder = JSONEncoder()

    static func decodeMessage(from data: Data) throws -> CodexRPCMessage {
        try decoder.decode(CodexRPCMessage.self, from: data)
    }

    static func encodeLine(_ request: CodexRPCRequest) throws -> Data {
        try line(encoder.encode(request))
    }

    static func encodeLine(_ notification: CodexRPCNotification) throws -> Data {
        try line(encoder.encode(notification))
    }

    static func decodeResult<T: Decodable>(_ type: T.Type, from value: CodexJSONValue) throws -> T {
        let data = try encoder.encode(value)
        return try decoder.decode(type, from: data)
    }

    private static func line(_ data: Data) -> Data {
        var output = data
        output.append(0x0A)
        return output
    }
}

