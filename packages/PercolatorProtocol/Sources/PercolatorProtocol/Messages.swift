import Foundation

public enum ClientKind: String, Codable, Hashable, Sendable {
    case mac, ios, cli, test
}

public struct Hello: Codable, Hashable, Sendable {
    public var protocolVersion: Int
    public var clientKind: ClientKind

    public init(protocolVersion: Int, clientKind: ClientKind) {
        self.protocolVersion = protocolVersion
        self.clientKind = clientKind
    }
}

public struct Snapshot: Codable, Hashable, Sendable {
    public var projects: [Project]
    public var sessions: [Session]

    public init(projects: [Project], sessions: [Session]) {
        self.projects = projects
        self.sessions = sessions
    }
}

public struct Welcome: Codable, Hashable, Sendable {
    public var protocolVersion: Int
    public var daemonVersion: String
    public var hostID: HostID
    public var snapshot: Snapshot
    /// Seq of the last event already reflected in `snapshot`; later events have a greater seq.
    public var seq: UInt64

    public init(protocolVersion: Int, daemonVersion: String, hostID: HostID, snapshot: Snapshot, seq: UInt64) {
        self.protocolVersion = protocolVersion
        self.daemonVersion = daemonVersion
        self.hostID = hostID
        self.snapshot = snapshot
        self.seq = seq
    }

    private enum CodingKeys: String, CodingKey { case protocolVersion, daemonVersion, hostID, snapshot, seq }

    /// Tolerant: a daemon that predates `seq` decodes as 0, meaning "every event is newer".
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
        daemonVersion = try container.decode(String.self, forKey: .daemonVersion)
        hostID = try container.decode(HostID.self, forKey: .hostID)
        snapshot = try container.decode(Snapshot.self, forKey: .snapshot)
        seq = try container.decodeIfPresent(UInt64.self, forKey: .seq) ?? 0
    }
}

public struct ProjectAddParams: Codable, Hashable, Sendable {
    public var path: String
    public init(path: String) { self.path = path }
}

/// How the client wants a new session's workspace created. `nil` in `SessionCreateParams` means "project default".
public enum WorkspaceRequest: Codable, Hashable, Sendable {
    case root
    case newWorktree(branch: String?, baseRef: String?)
    case existingWorktree(path: String)
}

public struct SessionCreateParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var name: String
    public var workspace: WorkspaceRequest?

    public init(projectID: ProjectID, name: String, workspace: WorkspaceRequest?) {
        self.projectID = projectID
        self.name = name
        self.workspace = workspace
    }
}

public struct SessionArchiveParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var removeWorktree: Bool
    public var force: Bool

    public init(sessionID: SessionID, removeWorktree: Bool, force: Bool) {
        self.sessionID = sessionID
        self.removeWorktree = removeWorktree
        self.force = force
    }
}

public struct ProtocolError: Error, Codable, Hashable, Sendable, CustomStringConvertible {
    public enum Code: String, Codable, Hashable, Sendable {
        case invalidRequest, notFound, gitFailed, workspaceDirty, versionMismatch, internalError, sessionBusy, launchFailed

        /// Tolerant: a code from a newer peer decodes as `internalError` instead of failing the whole envelope.
        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Code(rawValue: raw) ?? .internalError
        }
    }

    public var code: Code
    public var message: String

    public init(code: Code, message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { "\(code.rawValue): \(message)" }
}

public struct AgentPromptParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var text: String

    public init(agentID: AgentID, text: String) {
        self.agentID = agentID
        self.text = text
    }
}

/// Params for requests that only name an agent (`agent.interrupt`, `agent.subscribe`, `agent.unsubscribe`).
public struct AgentTarget: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public init(agentID: AgentID) { self.agentID = agentID }
}

/// The user's answer to a `PermissionRequest`.
public enum PermissionDecision: Codable, Hashable, Sendable {
    case allow
    case deny(message: String?)
    /// Answers to an `AskUserQuestion` request, keyed by question text; the value is the chosen label
    /// (several labels joined with ", " for multi-select).
    case answer([String: String])
}

public struct AgentRespondParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var requestID: String
    public var decision: PermissionDecision

    public init(agentID: AgentID, requestID: String, decision: PermissionDecision) {
        self.agentID = agentID
        self.requestID = requestID
        self.decision = decision
    }
}

/// An agent's conversation as of stream position `seq`; the stream continues with `seq + 1`.
public struct ConversationSnapshot: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var conversation: Conversation
    public var seq: UInt64

    public init(agentID: AgentID, conversation: Conversation, seq: UInt64) {
        self.agentID = agentID
        self.conversation = conversation
        self.seq = seq
    }
}
