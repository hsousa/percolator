import Foundation

/// What a remote connection subscribes to with `sub`/`unsub`. Wire form: `"session:<host>:<local>"`.
/// `session:<id>` groups one session's agent, terminal and diff streams.
public enum Topic: Hashable, Sendable, CustomStringConvertible {
    case session(SessionID)

    public init?(string: String) {
        let prefix = "session:"
        guard string.hasPrefix(prefix), let id = SessionID(string: String(string.dropFirst(prefix.count))) else { return nil }
        self = .session(id)
    }

    public var description: String {
        switch self {
        case .session(let id): "session:\(id)"
        }
    }
}

extension Topic: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let topic = Topic(string: string) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid topic: \(string)")
        }
        self = topic
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}
