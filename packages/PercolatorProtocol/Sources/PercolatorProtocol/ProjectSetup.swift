import Foundation

/// A project's setup with an agent (#1383): whether the Overview still offers it, and the chat that does it. Set only by the
/// daemon, persisted in the project row. Added in 272.
public struct ProjectSetup: Codable, Hashable, Sendable {
    /// The person dismissed the first-time card: hidden on every device, for good.
    public var dismissed: Bool
    /// The last setup chat, an agent of the project's workspace; it may be closed.
    public var agentID: AgentID?
    /// The person answered that chat's question or wrote to it. Until then the daemon refuses its settings writes.
    public var answered: Bool

    public init(dismissed: Bool = false, agentID: AgentID? = nil, answered: Bool = false) {
        self.dismissed = dismissed
        self.agentID = agentID
        self.answered = answered
    }

    private enum CodingKeys: String, CodingKey { case dismissed, agentID, answered }

    /// Tolerant: a malformed field reads as its default (`answered` false is the safe reading).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dismissed = (try? container.decodeIfPresent(Bool.self, forKey: .dismissed)) ?? false
        agentID = (try? container.decodeIfPresent(AgentID.self, forKey: .agentID)) ?? nil
        answered = (try? container.decodeIfPresent(Bool.self, forKey: .answered)) ?? false
    }
}

/// How a setup went in a throwaway worktree, already removed (`project.testSetup`). Added in 272 (#1383).
public struct ProjectSetupTest: Codable, Hashable, Sendable {
    /// Everything was copied and linked, and the command, if any, exited 0.
    public var passed: Bool
    /// Nil when there is no setup command, or it was stopped.
    public var exitCode: Int?
    public var timedOut: Bool
    public var seconds: Double
    /// What `worktrees.setup.copy` brought over, root-relative; at most `maxCopied`.
    public var copied: [String]
    /// What didn't go as set: a pattern that matches nothing, a file that couldn't be copied or linked.
    public var problems: [String]
    /// The end of what the command printed.
    public var output: String

    public static let maxCopied = 50
    public static let maxOutput = 8_000

    public init(
        passed: Bool, exitCode: Int? = nil, timedOut: Bool = false, seconds: Double = 0, copied: [String] = [], problems: [String] = [],
        output: String = ""
    ) {
        self.passed = passed
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.seconds = seconds
        self.copied = copied
        self.problems = problems
        self.output = output
    }
}
