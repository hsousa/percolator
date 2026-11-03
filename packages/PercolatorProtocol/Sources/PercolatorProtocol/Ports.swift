import Foundation

/// What started a discovered dev server.
/// Wire: `{"terminal": <id>}` or `{"agent": <id>}`, exactly one of the two; both, neither or a garbled id fails decode.
public enum ServerSource: Codable, Hashable, Sendable {
    case terminal(TerminalID)
    case agent(AgentID)

    private enum CodingKeys: String, CodingKey {
        case terminal, agent
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Exactly one known key: both or neither is not a source this version understands.
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown server source"))
        }
        switch key {
        case .terminal: self = .terminal(try container.decode(TerminalID.self, forKey: .terminal))
        case .agent: self = .agent(try container.decode(AgentID.self, forKey: .agent))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .terminal(let id): try container.encode(id, forKey: .terminal)
        case .agent(let id): try container.encode(id, forKey: .agent)
        }
    }
}

/// A dev server listening on a local port, owned by a session's terminal or agent process tree.
/// Added in 54 (#257).
public struct DiscoveredServer: Codable, Hashable, Sendable {
    public var port: Int
    public var url: String
    public var processName: String
    public var pid: Int32
    public var source: ServerSource

    public init(port: Int, url: String, processName: String, pid: Int32, source: ServerSource) {
        self.port = port
        self.url = url
        self.processName = processName
        self.pid = pid
        self.source = source
    }
}

/// Pushed (`ports` envelope) to connections that sent `ports.subscribe`: the session's current servers (full replacement).
/// Added in 54 (#257).
public struct PortsSnapshot: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var servers: [DiscoveredServer]

    public init(sessionID: SessionID, servers: [DiscoveredServer]) {
        self.sessionID = sessionID
        self.servers = servers
    }
}
