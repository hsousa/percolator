import Foundation

/// `Session.spawnBudget` (123, #699; one total since 131, #940, ADR 0023): how many sessions the person let this session's
/// agent start without asking again, all of them allowed to run at once. Person-granted only (the answer to a spawn
/// approval), revoked with `session.revokeSpawnBudget`. `spent` counts every child created under it, detached ones included.
/// A stored budget that still carries `maxConcurrent` decodes; the field is ignored and never written.
public struct SpawnBudget: Codable, Hashable, Sendable {
    public static let defaultMax = 5
    /// Upper bound the daemon accepts (a typed number can't open an unbounded budget).
    public static let ceiling = 50

    public var max: Int
    public var spent: Int

    public init(max: Int, spent: Int = 0) {
        self.max = max
        self.spent = spent
    }

    /// `max` in `1...ceiling`.
    public var isValid: Bool { (1...Self.ceiling).contains(max) && spent >= 0 }

    public var isExhausted: Bool { spent >= max }

    private enum CodingKeys: String, CodingKey { case max, spent }

    /// Tolerant: `spent` missing reads 0; a malformed budget is dropped by `Session`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        max = try container.decode(Int.self, forKey: .max)
        spent = (try? container.decodeIfPresent(Int.self, forKey: .spent)) ?? 0
    }
}

/// `session.spawn` (123, #699): tool connections only. The calling session's agent asks for a child session; answered with
/// `.sessionCreated` once the person allowed it (or a budget covered it).
public struct SessionSpawnParams: Codable, Hashable, Sendable {
    /// Longest `prompt` accepted, in UTF-8 bytes.
    public static let maxPromptBytes = 64 * 1024
    /// Longest `completion` accepted, in UTF-8 bytes (133, #943).
    public static let maxCompletionBytes = 1024

    public var sessionID: SessionID
    public var prompt: String
    /// Branch the child's worktree starts from; nil = the project's default branch.
    public var base: String?
    /// Work in the project root instead of a new worktree.
    public var projectRoot: Bool?
    /// Provider for the child; nil = the parent's.
    public var provider: ProviderID?
    /// Model and effort for the child (132, #938), validated against the child's provider like the status bar's picks;
    /// nil = the host default (never the parent's).
    public var model: String?
    public var effort: String?
    /// What the parent wants back when the child is done (133, #943): the daemon tells the child to include it in its
    /// `session_report`. Optional; malformed or blank decodes nil.
    public var completion: String?

    public init(
        sessionID: SessionID, prompt: String, base: String? = nil, projectRoot: Bool? = nil, provider: ProviderID? = nil,
        model: String? = nil, effort: String? = nil, completion: String? = nil
    ) {
        self.sessionID = sessionID
        self.prompt = prompt
        self.base = base
        self.projectRoot = projectRoot
        self.provider = provider
        self.model = model
        self.effort = effort
        self.completion = completion
    }

    private enum CodingKeys: String, CodingKey { case sessionID, prompt, base, projectRoot, provider, model, effort, completion }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        prompt = try container.decode(String.self, forKey: .prompt)
        base = try container.decodeIfPresent(String.self, forKey: .base)
        projectRoot = try container.decodeIfPresent(Bool.self, forKey: .projectRoot)
        provider = try container.decodeIfPresent(ProviderID.self, forKey: .provider)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        effort = try container.decodeIfPresent(String.self, forKey: .effort)
        completion = (try? container.decodeIfPresent(String.self, forKey: .completion)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// The person's answer to a spawn approval.
public enum SpawnApprovalAnswer: Codable, Hashable, Sendable {
    /// Allow this spawn and, for this session, as many in all as the host's spawn budget setting says (`HostSettings.spawnBudget`).
    case allow
    case deny
}

/// A pending spawn approval, pushed as `session.spawnApproval`; ends with `session.spawnApproval.resolved` (its `id`).
/// Texts are daemon-worded; `promptExcerpt` is the agent's prompt cut to `maxExcerptLength` characters, display only.
public struct SpawnApprovalRequest: Codable, Hashable, Sendable, Identifiable {
    public static let maxExcerptLength = 400

    public var id: String
    /// The asking (parent) session.
    public var sessionID: SessionID
    public var sessionName: String
    public var promptExcerpt: String
    /// Where the child would work: "a new worktree off main", "the project root".
    public var workspace: String
    public var expiresAt: Date

    public init(
        id: String, sessionID: SessionID, sessionName: String, promptExcerpt: String, workspace: String, expiresAt: Date
    ) {
        self.id = id
        self.sessionID = sessionID
        self.sessionName = sessionName
        self.promptExcerpt = promptExcerpt
        self.workspace = workspace
        self.expiresAt = expiresAt
    }
}

/// `session.spawnApproval.answer`: person-only -> `.accepted`; unknown id `notFound`.
public struct SpawnApprovalAnswerParams: Codable, Hashable, Sendable {
    public var requestID: String
    public var answer: SpawnApprovalAnswer

    public init(requestID: String, answer: SpawnApprovalAnswer) {
        self.requestID = requestID
        self.answer = answer
    }
}
