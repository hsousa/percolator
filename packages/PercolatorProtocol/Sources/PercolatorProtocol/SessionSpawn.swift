import Foundation

/// `Session.spawnBudget` (123, #699, ADR 0012): what the person let this session's agent spawn without asking each time.
/// Person-granted only (the answer to a spawn approval), revoked with `session.revokeSpawnBudget`. `spent` counts every
/// child created under it, detached ones included.
public struct SpawnBudget: Codable, Hashable, Sendable {
    public static let defaultMax = 5
    public static let defaultMaxConcurrent = 2
    /// Upper bound the daemon accepts for either figure (a person typing a number can't open an unbounded budget).
    public static let ceiling = 50

    public var max: Int
    public var maxConcurrent: Int
    public var spent: Int

    public init(max: Int, maxConcurrent: Int, spent: Int = 0) {
        self.max = max
        self.maxConcurrent = maxConcurrent
        self.spent = spent
    }

    /// Both figures in `1...ceiling`, `maxConcurrent <= max`.
    public var isValid: Bool {
        (1...Self.ceiling).contains(max) && (1...Self.ceiling).contains(maxConcurrent) && maxConcurrent <= max && spent >= 0
    }

    public var isExhausted: Bool { spent >= max }

    private enum CodingKeys: String, CodingKey { case max, maxConcurrent, spent }

    /// Tolerant: `spent` missing reads 0; a malformed budget is dropped by `Session`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        max = try container.decode(Int.self, forKey: .max)
        maxConcurrent = try container.decode(Int.self, forKey: .maxConcurrent)
        spent = (try? container.decodeIfPresent(Int.self, forKey: .spent)) ?? 0
    }
}

/// `session.spawn` (123, #699): tool connections only. The calling session's agent asks for a child session; answered with
/// `.sessionCreated` once the person allowed it (or a budget covered it).
public struct SessionSpawnParams: Codable, Hashable, Sendable {
    /// Longest `prompt` accepted, in UTF-8 bytes.
    public static let maxPromptBytes = 64 * 1024

    public var sessionID: SessionID
    public var prompt: String
    /// Branch the child's worktree starts from; nil = the project's default branch.
    public var base: String?
    /// Work in the project root instead of a new worktree.
    public var projectRoot: Bool?
    /// Provider for the child; nil = the parent's.
    public var provider: ProviderID?

    public init(sessionID: SessionID, prompt: String, base: String? = nil, projectRoot: Bool? = nil, provider: ProviderID? = nil) {
        self.sessionID = sessionID
        self.prompt = prompt
        self.base = base
        self.projectRoot = projectRoot
        self.provider = provider
    }
}

/// The person's answer to a spawn approval.
public enum SpawnApprovalAnswer: Codable, Hashable, Sendable {
    case allowOnce
    /// Allow this spawn and up to `max` in all, `maxConcurrent` at a time, for this session.
    case allowBudget(max: Int, maxConcurrent: Int)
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
    public var suggestedMax: Int
    public var suggestedMaxConcurrent: Int

    public init(
        id: String, sessionID: SessionID, sessionName: String, promptExcerpt: String, workspace: String, expiresAt: Date,
        suggestedMax: Int = SpawnBudget.defaultMax, suggestedMaxConcurrent: Int = SpawnBudget.defaultMaxConcurrent
    ) {
        self.id = id
        self.sessionID = sessionID
        self.sessionName = sessionName
        self.promptExcerpt = promptExcerpt
        self.workspace = workspace
        self.expiresAt = expiresAt
        self.suggestedMax = suggestedMax
        self.suggestedMaxConcurrent = suggestedMaxConcurrent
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
