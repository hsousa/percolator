import Foundation

/// Version 241's message field pins (#1607): 239's plus what a landing does and did.
extension WireSurfaceTests {
    static let messageFieldSurfaces241: [String: [String]] = messageFieldSurfaces239.merging([
        "AgentNotice": ["id", "landing", "level", "sentAt", "text", "toolUseID"],
        "MergeQueueLog": ["parts", "summary"],
        "LandingSummary": [
            "base", "branch", "buildCount", "builds", "commit", "commitCount", "commits", "entryID", "failure", "newCommitCount", "newCommits",
            "notice", "projectID", "state", "steps", "waitSeconds",
        ],
        "LandingSummary.Step": ["command", "kind", "lastOutputAt", "passedAt", "seconds", "skip", "startedAt", "state"],
        "LandingSummary.Build": ["id", "label", "position", "seconds", "startedAt", "state", "step"],
        "LandingSummary.Commit": ["id", "title"],
    ]) { $1 }
}
