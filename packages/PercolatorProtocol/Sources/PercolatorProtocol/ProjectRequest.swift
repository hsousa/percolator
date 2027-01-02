import Foundation

/// A project an agent asked the person to add (#1732, ADR 0078): a card in its session's chat, with no expiry, until they
/// answer. Lives in `Session.projectRequests` (persisted). Every text in it was cleaned by the daemon. Added in 279.
public struct ProjectRequest: Codable, Hashable, Sendable, Identifiable {
    public static let maxReasonLength = 400

    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        /// A folder that is on the host already.
        case folder
        case clone
        /// A new project.
        case create
    }

    public enum State: String, Codable, Hashable, Sendable {
        /// Waits for the person.
        case pending
        /// Allowed: the daemon is at it. Back to `pending` when it fails, so the person can allow it again or deny it.
        case working
        /// The person answered; only its agent is still to hear it (`projectID`: what was added, nil = denied). Never shown.
        case answered

        /// A newer daemon's reads as `working`: nothing to answer.
        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .working
        }
    }

    public var id: String
    public var kind: Kind
    /// `folder`: what becomes the project (a repository's root, symlinks resolved), or the folder as the agent named it where
    /// macOS guards it and nobody allowed a look yet.
    public var path: String?
    /// `clone`: `CloneSource.url`.
    public var url: String?
    /// The name asked for; always there for `create`. Nil: the detected one.
    public var name: String?
    /// Suggested by the agent (by default its own project's), then what the person last allowed.
    public var space: SpaceID?
    /// `clone` and `create`: the folder the project's goes in, as `space`. Nil: the space's default.
    public var parent: String?
    /// The agent's words.
    public var reason: String
    /// `folder`: what to warn about.
    public var risk: FolderRisk?
    public var requestedAt: Date
    /// The agent that asked, which hears the outcome.
    public var agentID: AgentID?
    public var state: State
    /// `working`: the `ProjectClone`.
    public var cloneID: String?
    /// Why the last allowed clone made nothing.
    public var failure: ProjectCloneFailure?
    /// `answered`: the project that was added.
    public var projectID: ProjectID?

    public init(
        id: String, kind: Kind, path: String? = nil, url: String? = nil, name: String? = nil, space: SpaceID? = nil, parent: String? = nil,
        reason: String, risk: FolderRisk? = nil, requestedAt: Date, agentID: AgentID? = nil, state: State = .pending, cloneID: String? = nil,
        failure: ProjectCloneFailure? = nil, projectID: ProjectID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.path = path
        self.url = url
        self.name = name
        self.space = space
        self.parent = parent
        self.reason = reason
        self.risk = risk
        self.requestedAt = requestedAt
        self.agentID = agentID
        self.state = state
        self.cloneID = cloneID
        self.failure = failure
        self.projectID = projectID
    }

    public var isPending: Bool { state == .pending }

    /// Strict about what it is for; the rest tolerant.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        let named: String? = switch kind {
        case .folder: path
        case .clone: url
        case .create: name
        }
        guard named != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A \(kind.rawValue) request without what it is for"))
        }
        space = try? container.decodeIfPresent(SpaceID.self, forKey: .space)
        parent = try? container.decodeIfPresent(String.self, forKey: .parent)
        reason = (try? container.decodeIfPresent(String.self, forKey: .reason)) ?? ""
        risk = try? container.decodeIfPresent(FolderRisk.self, forKey: .risk)
        requestedAt = try container.decode(Date.self, forKey: .requestedAt)
        agentID = try? container.decodeIfPresent(AgentID.self, forKey: .agentID)
        state = try container.decode(State.self, forKey: .state)
        cloneID = try? container.decodeIfPresent(String.self, forKey: .cloneID)
        failure = try? container.decodeIfPresent(ProjectCloneFailure.self, forKey: .failure)
        projectID = try? container.decodeIfPresent(ProjectID.self, forKey: .projectID)
    }
}

/// `session.requestProject`: an agent asks the person to add a project (#1732). Tools only, from their own session; never
/// waits for the answer, which the agent hears in a later turn. Added in 279.
public struct ProjectRequestParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var kind: ProjectRequest.Kind
    /// `folder`: absolute (a leading `~` is the host's home).
    public var path: String?
    /// `clone`: any spelling `CloneSource` reads.
    public var url: String?
    /// Required for `create`.
    public var name: String?
    /// A space's id or name; nil = that of the session's project.
    public var space: String?
    /// `clone` and `create`: the folder the project's goes in, absolute; nil = the space's default.
    public var parent: String?
    public var reason: String

    public init(
        sessionID: SessionID, kind: ProjectRequest.Kind, path: String? = nil, url: String? = nil, name: String? = nil, space: String? = nil,
        parent: String? = nil, reason: String
    ) {
        self.sessionID = sessionID
        self.kind = kind
        self.path = path
        self.url = url
        self.name = name
        self.space = space
        self.parent = parent
        self.reason = reason
    }
}

/// `session.requestProject`'s answer: one of the two. Added in 279 (#1732).
public struct ProjectRequested: Codable, Hashable, Sendable {
    /// A project, as its agent is told about it.
    public struct Added: Codable, Hashable, Sendable {
        public var id: ProjectID
        public var name: String
        public var path: String
        /// The space's name.
        public var space: String?

        public init(id: ProjectID, name: String, path: String, space: String? = nil) {
            self.id = id
            self.name = name
            self.path = path
            self.space = space
        }
    }

    /// The request that waits for the person.
    public var requestID: String?
    /// The folder is this project already: nothing was asked.
    public var project: Added?

    public init(requestID: String? = nil, project: Added? = nil) {
        self.requestID = requestID
        self.project = project
    }
}

/// `session.answerProjectRequest` -> `accepted`, person only: the daemon acts on these values, never on the agent's. Answered
/// once the project is there (a clone: once git starts). A refusal leaves the request waiting; `notFound`: it isn't there
/// any more. Added in 279 (#1732).
public struct ProjectRequestAnswerParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var requestID: String
    public var answer: SpawnApprovalAnswer
    /// `folder`: the path the card showed. An Allow for another one than the request has by now is refused.
    public var path: String?
    /// The project's name as the person left it; nil = the detected one (`create` needs one).
    public var name: String?
    public var space: SpaceID?
    /// `clone` and `create`: the folder the project's goes in, absolute; made when it doesn't exist.
    public var parent: String?
    /// `create`: as `ProjectCreateParams.git`.
    public var git: Bool?

    public init(
        sessionID: SessionID, requestID: String, answer: SpawnApprovalAnswer, path: String? = nil, name: String? = nil, space: SpaceID? = nil,
        parent: String? = nil, git: Bool? = nil
    ) {
        self.sessionID = sessionID
        self.requestID = requestID
        self.answer = answer
        self.path = path
        self.name = name
        self.space = space
        self.parent = parent
        self.git = git
    }
}
