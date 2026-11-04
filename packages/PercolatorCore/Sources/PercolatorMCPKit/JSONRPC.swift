import Foundation
import PercolatorProtocol

extension JSONValue {
    /// One line of JSON: no pretty printing, so no raw newline (string newlines are escaped).
    public func encodedLine() -> Data {
        // Encoding a JSONValue can't fail: every case is plain JSON (a non-finite number would, and is never built).
        (try? Self.lineEncoder.encode(self)) ?? Data("null".utf8)
    }

    public static func decode(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static let lineEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}

/// JSON-RPC 2.0 framing for MCP's stdio transport: one message per line.
public enum JSONRPC {
    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602

    /// A request (`id` set) or a notification (`id` nil).
    struct Message: Sendable {
        let id: JSONValue?
        let method: String
        let params: JSONValue?
    }

    /// What a line holds: a message to act on, an error to answer with, or nothing to answer (a blank line, or a
    /// response the client sent, which this server never asks for).
    enum Parsed: Sendable {
        case message(Message)
        case failure(id: JSONValue, code: Int, message: String)
        case ignored
    }

    static func parse(_ line: Data) -> Parsed {
        guard line.contains(where: { !isWhitespace($0) }) else { return .ignored }
        guard let value = try? JSONValue.decode(line) else {
            return .failure(id: .null, code: parseError, message: "Parse error")
        }
        guard let object = value.objectValue else {
            return .failure(id: .null, code: invalidRequest, message: "Invalid request: expected one JSON-RPC object")
        }
        let id = object["id"]
        switch id {
        case nil, .string?: break
        case .number(let number)? where Int(exactly: number) != nil: break
        default: return .failure(id: .null, code: invalidRequest, message: "Invalid request: id must be a string or an integer")
        }
        guard object["jsonrpc"] == .string("2.0") else {
            return .failure(id: id ?? .null, code: invalidRequest, message: "Invalid request: jsonrpc must be \"2.0\"")
        }
        guard let method = object["method"] else {
            if object["result"] != nil || object["error"] != nil { return .ignored }
            return .failure(id: id ?? .null, code: invalidRequest, message: "Invalid request: no method")
        }
        guard let name = method.stringValue else {
            return .failure(id: id ?? .null, code: invalidRequest, message: "Invalid request: method must be a string")
        }
        return .message(Message(id: id, method: name, params: object["params"]))
    }

    static func response(id: JSONValue, result: JSONValue) -> Data {
        JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "result": result]).encodedLine()
    }

    static func error(id: JSONValue, code: Int, message: String) -> Data {
        JSONValue.object([
            "jsonrpc": .string("2.0"), "id": id, "error": .object(["code": .number(Double(code)), "message": .string(message)]),
        ]).encodedLine()
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}

/// Splits a byte stream into lines on `\n` (dropping a trailing `\r`). A line longer than `maxLineBytes` is dropped
/// up to its newline and reported as `oversized`, so one runaway message can't grow memory without bound.
public struct LineSplitter: Sendable {
    public enum Line: Sendable, Equatable {
        case line(Data)
        case oversized
    }

    public let maxLineBytes: Int
    private var buffer = Data()
    private var overflowed = false

    public init(maxLineBytes: Int = 8 << 20) {
        precondition(maxLineBytes > 0, "maxLineBytes must be positive")
        self.maxLineBytes = maxLineBytes
    }

    public mutating func feed(_ byte: UInt8) -> Line? {
        if byte == 0x0A { return takeLine() }
        if overflowed { return nil }
        if buffer.count >= maxLineBytes {
            overflowed = true
            buffer = Data()
            return nil
        }
        buffer.append(byte)
        return nil
    }

    /// At end of input: the unterminated last line, if any.
    public mutating func finish() -> Line? {
        guard overflowed || !buffer.isEmpty else { return nil }
        return takeLine()
    }

    private mutating func takeLine() -> Line {
        defer {
            buffer = Data()
            overflowed = false
        }
        if overflowed { return .oversized }
        if buffer.last == 0x0D { buffer.removeLast() }
        return .line(buffer)
    }
}
