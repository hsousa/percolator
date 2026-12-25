import Foundation

/// Version 236's message field pins (#1600): 235's plus the commands the target branch shares.
extension WireSurfaceTests {
    static let messageFieldSurfaces236: [String: [String]] = messageFieldSurfaces235.merging([
        "ProjectMergeQueue": ["consent", "entries", "pause", "projectID", "recent", "request", "shared"],
        "MergeQueueCommands": ["landed", "verify"],
        "MergeQueueConsent": ["approvedAt", "destination", "isConfigured", "landed", "verify"],
        "MergeQueueConsentRequest": ["destination", "id", "isConfigured", "landed", "replaces", "requestedAt", "sessionID", "verify"],
        "MergeQueueConsentAnswerParams": ["allow", "landed", "projectID", "requestID", "verify"],
    ]) { $1 }
}
